import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;

import 'git_runner.dart';
import 'worktree_remove.dart';
import 'worktree_support.dart';

/// Worktree operations: create (or reuse), list and remove git worktrees at
/// `<mainRoot>/.worktrees/<branch-slug>`.
///
/// Nothing here discards work: an existing path is never deleted, removal
/// refuses uncommitted changes, and the only forced cleanup is of a
/// worktree (and branch) created by the same call when the project config
/// parity check fails.
class WorktreeOperations {
  /// The git root of the checkout that `project_dir` resolves to. May be
  /// the main worktree or a linked worktree.
  final Directory workingDir;

  /// The project directory (the repository root or a sub-folder of it).
  final Directory projectDir;

  final List<String> allowedPaths;

  WorktreeOperations({
    required this.workingDir,
    required this.projectDir,
    required this.allowedPaths,
  });

  /// The repository-side project path (worktree infix stripped), whose
  /// config and `.fvm` are the originals for parity.
  String get _originalProjectDir {
    final dir = p.normalize(p.absolute(projectDir.path));
    return stripWorktreeInfix(dir) ?? dir;
  }

  /// Create a worktree for [branch] at `<mainRoot>/.worktrees/<slug>`, or
  /// return the existing one for the same branch.
  ///
  /// A new branch starts at [from], or at the HEAD of [workingDir] when
  /// [from] is not given. [from] is refused for an existing branch.
  Future<CallToolResult> worktreeCreate(String? branch, String? from) async {
    if (requireString(branch, 'branch') case final error?) return error;
    final name = branch!;
    final fromRef = (from == null || from.isEmpty) ? null : from;

    final refCheck = await runGit(workingDir, [
      'check-ref-format',
      '--branch',
      name,
    ]);
    // check-ref-format expands `@{-1}` and similar; only accept a name that
    // is returned unchanged.
    if (refCheck.exitCode != 0 ||
        (refCheck.stdout as String).trim() != name ||
        name.startsWith('-')) {
      return validationError('branch', 'Invalid branch name: "$name"');
    }
    if (fromRef != null && fromRef.startsWith('-')) {
      return validationError('from', 'Invalid start point: "$fromRef"');
    }

    final mainRoot = await resolveMainWorktreeRoot(workingDir.path);
    final target = worktreePathFor(mainRoot, name);
    final projectRel = _relativeToRoot(_originalProjectDir, mainRoot);
    if (projectRel == null) {
      return validationError(
        'project_dir',
        'Project dir $_originalProjectDir is not inside the repository '
            'at $mainRoot',
      );
    }
    final worktreeProject = projectRel == '.'
        ? target
        : p.join(target, projectRel);

    if (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      return _reuseExisting(name, mainRoot, target, worktreeProject);
    }

    final branchExists = await _branchExists(name);
    if (branchExists && fromRef != null) {
      return validationError(
        'from',
        'Branch "$name" already exists. "from" only applies to new branches; '
            'omit it to check out the existing branch.',
      );
    }

    await addExcludeEntry(Directory(mainRoot), '$worktreesDirName/');

    // Run from the checkout that project_dir resolves to, so a new branch
    // defaults to that checkout's HEAD (git resolves the main repo).
    final addResult = await _gitWithLockRetry(
      branchExists
          ? ['worktree', 'add', target, name]
          : ['worktree', 'add', '-b', name, target, ?fromRef],
    );
    if (addResult.exitCode != 0) {
      final stderr = (addResult.stderr as String).trim();
      final hint = stderr.contains('already')
          ? '\nA branch can be checked out in only one worktree at a time. '
                'Use worktree-list to see where it is checked out.'
          : '';
      return textResult(
        'Error creating worktree for branch $name: $stderr$hint',
      );
    }

    final createdSha = branchExists ? null : await _branchSha(name);

    try {
      await ensureProjectConfigParity(
        originalProjectDir: _originalProjectDir,
        worktreeProjectDir: worktreeProject,
      );
    } on WorktreeParityError catch (e) {
      final notes = await _rollback(mainRoot, target, name, createdSha);
      return textResult(
        'Error: project config parity failed, so the worktree was removed.\n'
        '${e.message}${notes.isEmpty ? '' : '\n${notes.join('\n')}'}',
      );
    }

    final fvmNote = await _linkFvmNote(worktreeProject);
    return textResult(
      _describe(
        'Created worktree for branch $name',
        name,
        mainRoot,
        target,
        worktreeProject,
        fvmNote,
      ),
    );
  }

  /// List all worktrees: path, branch, short HEAD and flags.
  ///
  /// A worktree in which `git status` fails is flagged `broken` and explained
  /// below the list; it never fails the listing. The usual cause is a
  /// repository that was moved: git still lists the worktree (its directory
  /// exists, so it is not prunable), but the worktree's `.git` file points
  /// at the old location.
  Future<CallToolResult> worktreeList() async {
    final entries = await listWorktrees(workingDir);
    if (entries.isEmpty) return textResult('No worktrees');

    final mainPath = entries.first.path;
    final lines = <String>[];
    final broken = <String>[];
    for (final entry in entries) {
      final hasDir = !entry.prunable && Directory(entry.path).existsSync();
      final status = hasDir ? await _statusOf(entry.path) : null;
      if (status?.error case final error?) {
        broken.add('Broken: git status failed in ${entry.path}: $error');
      }
      final flags = <String>[
        if (entry.isMain) 'main',
        if (entry.locked) 'locked',
        if (entry.prunable) 'prunable',
        if (status?.error != null) 'broken',
        if (status?.dirty ?? false) 'dirty',
      ];
      final path = !entry.isMain && p.isWithin(mainPath, entry.path)
          ? p.relative(entry.path, from: mainPath)
          : entry.path;
      final branch = entry.branch ?? 'detached';
      final flagText = flags.isEmpty ? '' : '  [${flags.join(', ')}]';
      lines.add('$path  $branch  ${entry.shortHead}$flagText');
    }
    if (broken.isNotEmpty) {
      lines
        ..add('')
        ..addAll(broken)
        ..add(
          'The developer can repair a broken worktree with "git worktree '
          'repair <path>" run in $mainPath (when the repository was moved), '
          'or delete its directory and run "git worktree prune". Nothing '
          'was changed.',
        );
    }
    return textResult(lines.join('\n'));
  }

  /// `git status --porcelain` in the worktree at [path]: whether it reports
  /// changes, or the error when git cannot run there. Never throws.
  Future<({bool dirty, String? error})> _statusOf(String path) async {
    try {
      final result = await runGit(Directory(path), ['status', '--porcelain']);
      if (result.exitCode == 0) {
        final changes = (result.stdout as String).trim();
        return (dirty: changes.isNotEmpty, error: null);
      }
      final stderr = (result.stderr as String).trim();
      return (
        dirty: false,
        error: stderr.isEmpty
            ? 'exit code ${result.exitCode}'
            : stderr.split('\n').first,
      );
    } on ProcessException catch (e) {
      return (dirty: false, error: e.message);
    }
  }

  /// Remove the clean worktree for [branch] under `.worktrees/`, and with
  /// [deleteBranch] also the branch when it is fully merged. Refuses the
  /// worktree that [projectDir] lies in. See [removeWorktree].
  Future<CallToolResult> worktreeRemove(
    String? branch, {
    bool deleteBranch = false,
  }) => removeWorktree(
    gitRoot: workingDir,
    projectDir: projectDir,
    branch: branch,
    deleteBranch: deleteBranch,
  );

  /// Return the worktree at [target] when it is registered for [branch];
  /// otherwise explain the conflict. Never deletes anything.
  Future<CallToolResult> _reuseExisting(
    String branch,
    String mainRoot,
    String target,
    String worktreeProject,
  ) async {
    final entry = findWorktree(await listWorktrees(workingDir), target);
    if (entry == null) {
      return textResult(
        'Error: $target already exists but is not a registered git '
        'worktree. Move or remove it by hand, then retry. Nothing was '
        'changed.',
      );
    }
    if (entry.branch != branch) {
      final holds = entry.branch == null
          ? 'a detached HEAD (${entry.shortHead})'
          : 'branch ${entry.branch}';
      return textResult(
        'Error: worktree path $target already holds $holds, not $branch '
        '(branch names with the same slug share a path). Nothing was '
        'changed.',
      );
    }

    try {
      await ensureProjectConfigParity(
        originalProjectDir: _originalProjectDir,
        worktreeProjectDir: worktreeProject,
      );
    } on WorktreeParityError catch (e) {
      return textResult(
        'Error: worktree for branch $branch exists at $target, but project '
        'config parity failed. The worktree was left as is.\n${e.message}',
      );
    }
    final fvmNote = await _linkFvmNote(worktreeProject);
    return textResult(
      _describe(
        'Worktree already exists for branch $branch',
        branch,
        mainRoot,
        target,
        worktreeProject,
        fvmNote,
      ),
    );
  }

  String _describe(
    String headline,
    String branch,
    String mainRoot,
    String target,
    String worktreeProject,
    String? fvmNote,
  ) {
    final slugPath = p.relative(target, from: mainRoot);
    return [
      headline,
      'Path: $target ($slugPath)',
      'Project path: $worktreeProject',
      ?fvmNote,
      '',
      'Edit files with the filesystem tool as $slugPath/<path>',
      'Use worktree=$branch with git status/add/unstage/commit/diff/log/'
          'merge/stash/tag-create',
    ].join('\n');
  }

  /// Link `.fvm` into the worktree. A failure is reported, not fatal: the
  /// SDK pin does not affect tool permissions.
  Future<String?> _linkFvmNote(String worktreeProject) async {
    try {
      final linked = await linkFvm(
        originalProjectDir: _originalProjectDir,
        worktreeProjectDir: worktreeProject,
      );
      return linked ? 'Linked .fvm from $_originalProjectDir' : null;
    } catch (e) {
      return 'Warning: could not link .fvm: $e';
    }
  }

  /// Remove the worktree just created at [target] and, when this call
  /// created the branch, delete it only if it still points at [createdSha].
  Future<List<String>> _rollback(
    String mainRoot,
    String target,
    String branch,
    String? createdSha,
  ) async {
    final notes = <String>[];
    // --force: the worktree was created by this call and holds only the
    // copied config, no user work.
    final remove = await runGit(Directory(mainRoot), [
      'worktree',
      'remove',
      '--force',
      target,
    ]);
    if (remove.exitCode != 0) {
      notes.add('Warning: could not remove $target: ${remove.stderr}');
    }
    if (createdSha != null) {
      // Compare-and-delete: refuses if the branch moved since creation.
      final delete = await runGit(Directory(mainRoot), [
        'update-ref',
        '-d',
        'refs/heads/$branch',
        createdSha,
      ]);
      if (delete.exitCode != 0) {
        notes.add('Warning: could not delete branch $branch: ${delete.stderr}');
      }
    }
    return notes;
  }

  Future<ProcessResult> _gitWithLockRetry(List<String> args) async {
    for (var attempt = 1; ; attempt++) {
      final result = await runGit(workingDir, args);
      if (result.exitCode == 0 ||
          attempt >= 3 ||
          !isTransientLockError(result.stderr as String)) {
        return result;
      }
      await Future<void>.delayed(Duration(milliseconds: 150 * attempt));
    }
  }

  Future<bool> _branchExists(String branch) async {
    final result = await runGit(workingDir, [
      'show-ref',
      '--verify',
      '--quiet',
      'refs/heads/$branch',
    ]);
    return result.exitCode == 0;
  }

  Future<String?> _branchSha(String branch) async {
    final result = await runGit(workingDir, [
      'rev-parse',
      '--verify',
      'refs/heads/$branch',
    ]);
    return result.exitCode == 0 ? (result.stdout as String).trim() : null;
  }
}

/// [path] relative to [root], or null when it is outside. Tries the given
/// spellings first, then resolved paths (macOS `/var` vs `/private/var`).
String? _relativeToRoot(String path, String root) {
  for (final (a, b) in [
    (path, root),
    (canonicalPath(path), canonicalPath(root)),
  ]) {
    if (p.equals(a, b)) return '.';
    if (p.isWithin(b, a)) return p.relative(a, from: b);
  }
  return null;
}
