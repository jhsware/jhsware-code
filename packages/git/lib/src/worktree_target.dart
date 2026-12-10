import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;

import 'worktree_support.dart';

// Targeting of operations at a worktree, with the `worktree` argument (see
// `gitWorktreeTargetOperations`) or with a `project_dir` inside
// `.worktrees/<slug>`. The rules match the filesystem MCP's
// `.worktrees/<slug>/<path>` handling: only a session on the main checkout
// may target a worktree, and the worktree gets exactly the allowed paths of
// the registered project.

/// Where a worktree-targeted operation runs.
///
/// - [workingDir]: the worktree root (git runs here).
/// - [projectDir]: the project folder inside the worktree.
/// - [allowedPaths]: the registered project's allowed paths, remapped into
///   the worktree.
/// - [branch]: the branch checked out in the worktree.
/// - [relPath]: the worktree root relative to the main checkout
///   (`.worktrees/<slug>`).
typedef WorktreeTarget = ({
  Directory workingDir,
  Directory projectDir,
  List<String> allowedPaths,
  String branch,
  String relPath,
});

/// Resolve the worktree for [branch], for a session whose (registered)
/// [projectDir] lies in the main checkout at [gitRoot].
///
/// Returns the target, or an error message when the worktree cannot be
/// used: [projectDir] is not in the main checkout, no worktree for [branch]
/// exists at `<gitRoot>/.worktrees/<slug>`, git does not list it with
/// [branch] checked out, or [branch] is checked out in the main checkout.
///
/// Allowed paths outside [gitRoot] are dropped: they cannot address files
/// in the worktree.
Future<({WorktreeTarget? target, String? error})> resolveWorktreeTarget({
  required String gitRoot,
  required String projectDir,
  required List<String> allowedPaths,
  required String branch,
}) async {
  final root = p.normalize(p.absolute(gitRoot));
  final project = p.normalize(p.absolute(projectDir));

  // 1. Only a session on the main checkout may target a worktree.
  if (stripWorktreeInfix(project) != null ||
      FileSystemEntity.typeSync(p.join(root, '.git'), followLinks: false) !=
          FileSystemEntityType.directory) {
    return _refuse(
      'worktree can only be used when project_dir is the main checkout; '
      'this session already runs in a worktree. Omit worktree to run git '
      'in the current checkout.',
    );
  }

  final slug = slugifyBranch(branch);
  if (slug.isEmpty || slug == '.' || slug == '..') {
    return _refuse(
      'Invalid worktree branch "$branch". Use worktree-list to see the '
      'worktrees.',
    );
  }

  final List<WorktreeEntry> entries;
  try {
    entries = await listWorktrees(Directory(root));
  } on StateError catch (e) {
    return _refuse('Could not list worktrees: ${e.message}');
  }

  // 2. The main checkout's branch is never a worktree target.
  final mainEntry = entries.where((e) => e.isMain).firstOrNull;
  if (mainEntry != null && mainEntry.branch == branch) {
    return _refuse(
      'Branch "$branch" is checked out in the main checkout, not in a '
      'worktree. Omit worktree to run git there, or use worktree-list to '
      'see the worktrees.',
    );
  }

  // 3. The worktree must exist at `.worktrees/<slug>` and be listed by git
  //    with [branch] checked out.
  final wtRoot = worktreePathFor(root, branch);
  final relPath = p.relative(wtRoot, from: root);
  if (FileSystemEntity.typeSync(wtRoot) != FileSystemEntityType.directory) {
    return _refuse(
      'No worktree for branch "$branch". Use worktree-list or '
      'worktree-create.',
    );
  }
  final entry = findWorktree(entries, wtRoot);
  if (entry == null) {
    return _refuse(
      '$relPath is not a registered git worktree. Use worktree-list or '
      'worktree-create.',
    );
  }
  if (entry.isMain) {
    return _refuse(
      'The main checkout is not a valid worktree target. Use worktree-list '
      'or worktree-create.',
    );
  }
  if (entry.branch != branch) {
    final actual = entry.branch == null
        ? 'a detached HEAD'
        : 'branch "${entry.branch}"';
    return _refuse(
      '$relPath has $actual checked out, not "$branch". Use worktree-list '
      'to find the worktree for a branch.',
    );
  }

  // 4. Map the project folder and the allowed paths into the worktree.
  final projectRel = p.relative(project, from: root);
  final wtProject = projectRel == '.' ? wtRoot : p.join(wtRoot, projectRel);
  final remapped = <String>[
    for (final allowed in allowedPaths)
      ?_remapAllowedPath(root, wtRoot, allowed),
  ];

  return (
    target: (
      workingDir: Directory(wtRoot),
      projectDir: Directory(wtProject),
      allowedPaths: remapped,
      branch: branch,
      relPath: relPath,
    ),
    error: null,
  );
}

/// The branch of the worktree that a worktree-side `project_dir` stands
/// for, when the server is registered on the main checkout.
///
/// A caller may pass `<root>/.worktrees/<slug>[/<sub>]` as `project_dir`;
/// `resolveProjectDirAlias` maps it to the registered repository-side
/// [resolvedProjectDir]. Git must then run in that worktree: running it in
/// [resolvedProjectDir] would merge, commit or switch branches in the main
/// checkout.
///
/// Returns no branch and no error when nothing was aliased: [requestedDir]
/// is repository-side, or [resolvedProjectDir] is itself worktree-side (the
/// server is registered on the worktree, and git already runs there).
///
/// Returns an error, never a fallback to the main checkout, when the
/// worktree cannot be used: [readOnly] (a read-only server reads only the
/// folder it was started on), `.worktrees/<slug>` is not a registered
/// worktree, it has a detached HEAD, or its branch does not belong to that
/// folder.
Future<({String? branch, String? error})> impliedWorktreeBranch({
  required String requestedDir,
  required String resolvedProjectDir,
  required String gitRoot,
  bool readOnly = false,
}) async {
  ({String? branch, String? error}) refuse(String message) =>
      (branch: null, error: message);

  final requested = p.normalize(p.absolute(requestedDir));
  if (stripWorktreeInfix(requested) == null ||
      stripWorktreeInfix(resolvedProjectDir) != null) {
    return (branch: null, error: null);
  }

  final segments = p.split(requested);
  final index = segments.indexOf(worktreesDirName);
  final slug = segments[index + 1];
  final relPath = p.join(worktreesDirName, slug);

  if (readOnly) {
    return refuse(
      'project_dir "$requestedDir" is inside the git worktree $relPath, but '
      'this read-only server reads only "$resolvedProjectDir". Pass that '
      'directory as project_dir.',
    );
  }

  final List<WorktreeEntry> entries;
  try {
    entries = await listWorktrees(Directory(gitRoot));
  } on StateError catch (e) {
    return refuse('Could not list worktrees: ${e.message}');
  }

  final entry = findWorktree(
    entries,
    p.joinAll(segments.sublist(0, index + 2)),
  );
  if (entry == null || entry.isMain) {
    return refuse(
      'project_dir "$requestedDir" is inside $relPath, which is not a '
      'registered git worktree. Use worktree-list to see the worktrees. '
      'Nothing was run.',
    );
  }
  final branch = entry.branch;
  if (branch == null) {
    return refuse(
      'The worktree at $relPath has a detached HEAD, so the git tool cannot '
      'run in it. Use worktree-list to see the worktrees. Nothing was run.',
    );
  }
  if (slugifyBranch(branch) != slug) {
    return refuse(
      'The worktree at $relPath has branch "$branch" checked out, which does '
      'not belong to that folder, so the git tool cannot run in it. Use '
      'worktree-list to see the worktrees. Nothing was run.',
    );
  }
  return (branch: branch, error: null);
}

/// Why [operation] cannot run for a worktree-side `project_dir` that stands
/// for the worktree of [branch] (see [impliedWorktreeBranch]), or null when
/// it can.
///
/// - A [worktreeArg] that names another worktree contradicts `project_dir`.
/// - `branch-create` and `branch-switch` would change the branch checked
///   out in the worktree, which breaks the link between `.worktrees/<slug>`
///   and its branch that worktree targeting, merge and remove rely on.
String? impliedWorktreeRefusal({
  required String operation,
  required String branch,
  required Object? worktreeArg,
}) {
  final relPath = p.join(worktreesDirName, slugifyBranch(branch));
  if (worktreeArg != null && worktreeArg != branch) {
    return 'project_dir is inside the worktree for branch "$branch" '
        '($relPath), but worktree is "$worktreeArg". Omit worktree, or pass '
        'the main checkout as project_dir.';
  }
  if (operation == 'branch-create' || operation == 'branch-switch') {
    return '$operation would change the branch checked out in the worktree '
        'at $relPath (branch "$branch"). Use worktree-create to start a new '
        'branch in its own worktree, or pass the main checkout as '
        'project_dir to switch branches there. Nothing was changed.';
  }
  return null;
}

/// First line of every response to a worktree-targeted call.
String worktreeResultLine(WorktreeTarget target) =>
    '[worktree ${target.branch}: ${target.relPath}]';

/// [result] with [line] put in front of its first text content (on a line
/// of its own). `isError`, structured content and meta are kept. When
/// [result] has no text content, [line] is added as the first content.
CallToolResult prefixResult(CallToolResult result, String line) {
  final content = <Content>[...result.content];
  final index = content.indexWhere((c) => c is TextContent);
  if (index < 0) {
    content.insert(0, TextContent(text: line));
  } else {
    final text = (content[index] as TextContent).text;
    content[index] = TextContent(text: '$line\n$text');
  }
  final json = result.toJson()
    ..['content'] = [for (final c in content) c.toJson()];
  return CallToolResult.fromJson(json);
}

/// [allowed] (a path in the main checkout at [root]) mapped into the
/// worktree at [wtRoot], or null when it is outside [root].
String? _remapAllowedPath(String root, String wtRoot, String allowed) {
  final normalized = p.normalize(p.absolute(allowed));
  if (p.equals(normalized, root)) return wtRoot;
  if (!p.isWithin(root, normalized)) return null;
  return p.join(wtRoot, p.relative(normalized, from: root));
}

({WorktreeTarget? target, String? error}) _refuse(String message) =>
    (target: null, error: message);
