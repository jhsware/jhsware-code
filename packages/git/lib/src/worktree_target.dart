import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;

import 'worktree_support.dart';

// Targeting of working-tree operations (status, add, unstage, commit, diff,
// log) at a worktree with the `worktree` argument. The rules match the
// filesystem MCP's `.worktrees/<slug>/<path>` handling: only a session on
// the main checkout may target a worktree, and the worktree gets exactly
// the allowed paths of the registered project.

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
