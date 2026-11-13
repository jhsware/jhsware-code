import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;

import 'git_runner.dart';
import 'worktree_support.dart';

/// Maximum number of `git status --porcelain` lines shown in a refusal.
const _maxStatusLines = 20;

/// Remove the worktree for [branch] at `<mainRoot>/.worktrees/<slug>`.
///
/// Guard rails (there is no force option):
/// - only worktrees under `.worktrees/` are removed, never the main one;
/// - never the worktree that [projectDir] (the session's registered
///   project dir, not a `worktree` target) lies in;
/// - a locked worktree, a merge or rebase in progress, and any uncommitted
///   change (including untracked files that are not ignored) are refused;
/// - `git worktree remove` runs without `--force`.
///
/// Ignored files (such as the config copy and `.fvm` link that
/// worktree-create excludes) do not block removal.
///
/// With [deleteBranch], `git branch -d` deletes the branch only when it is
/// fully merged. Otherwise the branch is kept and the result says so; the
/// worktree removal still succeeds.
Future<CallToolResult> removeWorktree({
  required Directory gitRoot,
  required Directory projectDir,
  required String? branch,
  bool deleteBranch = false,
}) async {
  if (requireString(branch, 'branch') case final error?) return error;
  final name = branch!;
  if (name.startsWith('-')) {
    return validationError('branch', 'Invalid branch name: "$name"');
  }

  final mainRoot = await resolveMainWorktreeRoot(gitRoot.path);
  final target = worktreePathFor(mainRoot, name);
  final slugPath = p.relative(target, from: mainRoot);
  final entries = await listWorktrees(gitRoot);
  final entry = findWorktree(entries, target);

  if (entry == null || entry.branch != name) {
    final holder = entries.where((e) => e.branch == name).firstOrNull;
    if (holder != null && holder.isMain) return _mainRefusal(name, mainRoot);
    if (holder != null) {
      return textResult(
        'Error: branch "$name" is checked out in the worktree at '
        '${holder.path}, which is not under $worktreesDirName/ and is not '
        'managed by the git tool. Nothing was removed.',
      );
    }
    return textResult(
      'Error: No worktree for branch "$name". Use worktree-list.',
    );
  }
  if (entry.isMain) return _mainRefusal(name, mainRoot);

  if (_isSameOrInside(projectDir.path, target)) {
    return textResult(
      'Error: Cannot remove the worktree this session runs in '
      '($slugPath contains project_dir ${projectDir.path}). Remove it from a '
      'session that runs in the main checkout. Nothing was removed.',
    );
  }

  if (entry.locked) {
    return textResult(
      'Error: worktree $slugPath is locked. The developer must unlock it '
      '(git worktree unlock $target) before it can be removed. Nothing was '
      'removed.',
    );
  }

  final mainDir = Directory(mainRoot);
  if (entry.prunable || !Directory(entry.path).existsSync()) {
    return _pruneMissing(mainDir, target, slugPath, name, deleteBranch);
  }

  if (await hasMergeOrRebaseInProgress(entry.path)) {
    return textResult(
      'Error: a merge or rebase is in progress in worktree $slugPath, so it '
      'was not removed. Finish it (resolve the conflicts, then git add and '
      'commit with worktree=$name), or abort a worktree-merge sync with '
      'worktree-merge branch=$name abort=true. Nothing was removed.',
    );
  }

  final status = await runGit(Directory(entry.path), ['status', '--porcelain']);
  if (status.exitCode != 0) {
    return textResult(
      'Error: git status failed in $slugPath: ${_stderr(status)}. Nothing '
      'was removed.',
    );
  }
  final changes = (status.stdout as String)
      .split('\n')
      .where((line) => line.trim().isNotEmpty)
      .toList();
  if (changes.isNotEmpty) {
    return textResult(
      [
        'Error: worktree $slugPath has uncommitted changes, so it was not '
            'removed. Commit them (git add, then commit with worktree=$name) '
            'and retry; use unstage first to keep files out of the commit. '
            'The tool never discards uncommitted work.',
        ...changes.take(_maxStatusLines),
        if (changes.length > _maxStatusLines)
          '... and ${changes.length - _maxStatusLines} more',
      ].join('\n'),
    );
  }

  final remove = await runGit(mainDir, ['worktree', 'remove', entry.path]);
  if (remove.exitCode != 0) {
    return textResult('Error removing worktree $slugPath: ${_stderr(remove)}');
  }
  final prune = await runGit(mainDir, ['worktree', 'prune']);

  return textResult(
    [
      'Removed worktree $slugPath (branch $name)',
      if (prune.exitCode != 0)
        'Warning: git worktree prune failed: ${_stderr(prune)}',
      if (deleteBranch) await _deleteBranch(mainDir, name),
    ].join('\n'),
  );
}

/// The worktree is registered but its directory is gone: prune the stale
/// entry, then honor [deleteBranch].
Future<CallToolResult> _pruneMissing(
  Directory mainDir,
  String target,
  String slugPath,
  String branch,
  bool deleteBranch,
) async {
  final prune = await runGit(mainDir, ['worktree', 'prune']);
  if (prune.exitCode != 0) {
    return textResult(
      'Error: the directory of worktree $slugPath is gone, but git worktree '
      'prune failed: ${_stderr(prune)}',
    );
  }
  if (findWorktree(await listWorktrees(mainDir), target) != null) {
    return textResult(
      'Error: the directory of worktree $slugPath is gone, but git worktree '
      'prune kept its entry. Check worktree-list.',
    );
  }
  return textResult(
    [
      'Worktree directory was already gone; pruned stale entry for '
          '$slugPath (branch $branch)',
      if (deleteBranch) await _deleteBranch(mainDir, branch),
    ].join('\n'),
  );
}

/// `git branch -d` (merged only, never `-D`). Returns the note to report.
Future<String> _deleteBranch(Directory mainDir, String branch) async {
  final result = await runGit(mainDir, ['branch', '-d', branch]);
  if (result.exitCode == 0) return 'Deleted branch $branch';
  final stderr = _stderr(result);
  if (stderr.contains('not fully merged')) {
    return 'Branch $branch kept: not fully merged (git branch -d refused).';
  }
  return 'Branch $branch kept: git branch -d failed: $stderr';
}

CallToolResult _mainRefusal(String branch, String mainRoot) => textResult(
  'Error: branch "$branch" is checked out in the main worktree ($mainRoot), '
  'which cannot be removed. Nothing was removed.',
);

/// Whether [path] equals [dir] or lies inside it, comparing both the given
/// and the symlink-resolved spellings.
bool _isSameOrInside(String path, String dir) {
  for (final (a, b) in [
    (p.normalize(p.absolute(path)), p.normalize(p.absolute(dir))),
    (canonicalPath(path), canonicalPath(dir)),
  ]) {
    if (p.equals(a, b) || p.isWithin(b, a)) return true;
  }
  return false;
}

String _stderr(ProcessResult result) {
  final stderr = (result.stderr as String).trim();
  return stderr.isNotEmpty ? stderr : (result.stdout as String).trim();
}
