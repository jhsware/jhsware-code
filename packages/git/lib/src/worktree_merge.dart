import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;

import 'git_runner.dart';
import 'worktree_support.dart';

/// Merge the worktree branch [branch] into the base branch that is checked
/// out in the main checkout, without ever leaving conflicts there.
///
/// - Phase A (sync, in the worktree): when the base has commits that
///   [branch] lacks, `git merge --no-ff --no-edit <base>` runs inside the
///   worktree. Conflicts stay in the worktree; the call stops and lists the
///   conflicted files. Resolve them there and call again, or pass
///   [abort] = true to abort that merge.
/// - Phase B (land, in the main checkout): `git merge --no-ff <branch>`.
///   After Phase A the branch contains the base, so this cannot conflict.
///
/// [into] is the base branch and must be the branch checked out in the main
/// checkout (the default). The tool never switches branches there, never
/// discards uncommitted work, and never removes the worktree or the branch.
///
/// Allowed paths: the merge touches whole trees, so like the `merge`
/// operation it is not filtered per file.
Future<CallToolResult> worktreeMerge({
  required Directory gitRoot,
  required String? branch,
  String? into,
  bool abort = false,
}) async {
  if (requireString(branch, 'branch') case final error?) return error;
  final name = branch!;
  final requestedBase = (into == null || into.isEmpty) ? null : into;
  if (requestedBase == name) {
    return validationError(
      'into',
      'branch and into are both "$name". Pass the worktree branch as branch '
          'and the base checked out in the main checkout as into.',
    );
  }

  final mainRoot = await resolveMainWorktreeRoot(gitRoot.path);
  final entries = await listWorktrees(gitRoot);
  final wtPath = worktreePathFor(mainRoot, name);
  final slugPath = p.relative(wtPath, from: mainRoot);
  final wt = findWorktree(entries, wtPath);
  if (entries.isEmpty || wt == null || wt.isMain || wt.branch != name) {
    return textResult(
      'Error: No worktree for branch "$name". Use worktree-list.',
    );
  }
  final wtDir = Directory(wt.path);
  final mainDir = Directory(mainRoot);

  if (abort) return _abort(wtDir, name, slugPath);

  // Base: the branch checked out in the main checkout.
  final main = entries.first;
  final mainBranch = main.branch;
  if (main.detached || mainBranch == null) {
    return textResult(
      'Error: the main checkout ($mainRoot) has a detached HEAD. Check out '
      'the base branch there first; the tool does not switch branches in '
      'the main checkout. Nothing was changed.',
    );
  }
  if (requestedBase != null && requestedBase != mainBranch) {
    return textResult(
      'Error: Base "$requestedBase" must be checked out in the main checkout '
      '(currently "$mainBranch"). The tool does not switch branches there. '
      'Nothing was changed.',
    );
  }
  final base = requestedBase ?? mainBranch;
  if (base == name) {
    return validationError('branch', 'branch and base are both "$name".');
  }

  // Worktree: no merge in progress, no uncommitted changes.
  if (await hasMergeOrRebaseInProgress(wt.path)) {
    final conflicts = await _conflictedFiles(wtDir, slugPath);
    return textResult(
      [
        'Error: a merge or rebase is in progress in worktree $slugPath. '
            'Nothing was changed.',
        ..._conflictList(conflicts),
        '',
        ..._nextSteps(name, base),
      ].join('\n'),
    );
  }
  if (await isWorktreeDirty(wt.path)) {
    return textResult(
      'Error: worktree $slugPath has uncommitted changes. Commit them (git '
      'add + commit with worktree=$name) or unstage them, then retry. '
      'Nothing was changed.',
    );
  }

  // Main checkout: no merge or rebase in progress, no tracked changes.
  if (await hasMergeOrRebaseInProgress(mainRoot)) {
    return textResult(
      'Error: a merge or rebase is in progress in the main checkout '
      '($mainRoot). The developer must finish or abort it first. Nothing '
      'was changed.',
    );
  }
  final mainStatus = await runGit(mainDir, [
    'status',
    '--porcelain',
    '--untracked-files=no',
  ]);
  if (mainStatus.exitCode != 0) {
    return textResult(
      'Error: git status failed in $mainRoot: '
      '${(mainStatus.stderr as String).trim()}',
    );
  }
  final mainChanges = (mainStatus.stdout as String).trimRight();
  if (mainChanges.isNotEmpty) {
    return textResult(
      'Error: the main checkout ($mainRoot) has uncommitted changes to '
      'tracked files. The developer must commit or stash them first. '
      'Nothing was changed.\n$mainChanges',
    );
  }

  // Merge commits alone (e.g. an earlier sync) are not worth landing.
  final ahead = await _countCommits(mainDir, [
    '--no-merges',
    'refs/heads/$base..refs/heads/$name',
  ]);
  if (ahead == null) {
    return textResult('Error: could not compare $name with $base.');
  }
  if (ahead == 0) {
    return textResult(
      'Nothing to merge: $name has no commits that are not in $base.',
    );
  }

  // Phase A: sync the base into the branch inside the worktree.
  final behind = await _countCommits(mainDir, [
    'refs/heads/$name..refs/heads/$base',
  ]);
  if (behind == null) {
    return textResult('Error: could not compare $base with $name.');
  }
  final String phaseA;
  if (behind == 0) {
    phaseA = 'skipped (branch already contains $base)';
  } else {
    final syncError = await _sync(wtDir, name, base, slugPath);
    if (syncError != null) return syncError;
    phaseA = 'merged $behind commit(s) from $base into $name';
  }

  // Phase B: land the branch in the main checkout.
  final ancestor = await runGit(mainDir, [
    'merge-base',
    '--is-ancestor',
    'refs/heads/$base',
    'refs/heads/$name',
  ]);
  if (ancestor.exitCode != 0) {
    return textResult(
      'Error: $base is not contained in $name, so landing could conflict in '
      'the main checkout. Nothing was merged into $base.\nPhase A: $phaseA',
    );
  }
  final land = await runGit(mainDir, [
    'merge',
    '--no-ff',
    '--no-edit',
    '-m',
    "Merge branch '$name'",
    name,
  ]);
  if (land.exitCode != 0) {
    final details = _output(land);
    var note = '';
    if (await hasMergeOrRebaseInProgress(mainRoot)) {
      final undo = await runGit(mainDir, ['merge', '--abort']);
      note = undo.exitCode == 0
          ? '\nThe merge in the main checkout was aborted.'
          : '\nWarning: could not abort the merge in the main checkout: '
                '${(undo.stderr as String).trim()}';
    }
    return textResult('Error in phase B: $details$note\nPhase A: $phaseA');
  }

  final head = await runGit(mainDir, ['log', '-1', '--format=%h %s']);
  final commit = (head.stdout as String).trim();
  return textResult(
    [
      'Merged $name into $base',
      'Phase A: $phaseA',
      'Phase B: merged $name into $base ($commit)',
      'Worktree $slugPath still exists. Remove it with worktree-remove '
          '(delete_branch=true to also delete the merged branch).',
    ].join('\n'),
  );
}

/// Abort an in-progress merge in the worktree.
Future<CallToolResult> _abort(
  Directory wtDir,
  String branch,
  String slugPath,
) async {
  if (!await hasMergeOrRebaseInProgress(wtDir.path)) {
    return textResult('No merge in progress in worktree $branch');
  }
  final result = await runGit(wtDir, ['merge', '--abort']);
  if (result.exitCode != 0) {
    return textResult(
      'Error aborting the merge in worktree $branch ($slugPath): '
      '${_output(result)}',
    );
  }
  return textResult('Aborted merge in worktree $branch ($slugPath)');
}

/// Phase A: merge [base] into [branch] inside the worktree. Returns null on
/// success, or the result to return (conflict report or error).
Future<CallToolResult?> _sync(
  Directory wtDir,
  String branch,
  String base,
  String slugPath,
) async {
  final args = [
    'merge',
    '--no-ff',
    '--no-edit',
    '-m',
    "Merge branch '$base' into $branch",
  ];
  var result = await runGit(wtDir, [...args, base]);
  if (result.exitCode != 0 &&
      (result.stderr as String).contains(
        'refusing to merge unrelated histories',
      )) {
    result = await runGit(wtDir, [
      ...args,
      '--allow-unrelated-histories',
      base,
    ]);
  }
  if (result.exitCode == 0) return null;

  final output = '${result.stdout}\n${result.stderr}';
  if (output.contains('CONFLICT') ||
      await hasMergeOrRebaseInProgress(wtDir.path)) {
    final conflicts = await _conflictedFiles(wtDir, slugPath);
    return textResult(
      [
        'Phase A stopped: merging $base into $branch in worktree $slugPath '
            'produced conflicts. The main checkout was not touched.',
        ..._conflictList(conflicts),
        '',
        ..._nextSteps(branch, base),
      ].join('\n'),
    );
  }
  return textResult('Error in phase A: ${_output(result)}');
}

/// Conflicted files in the worktree, as `.worktrees/<slug>/<file>`.
Future<List<String>> _conflictedFiles(Directory wtDir, String slugPath) async {
  final result = await runGit(wtDir, [
    'diff',
    '--name-only',
    '--diff-filter=U',
  ]);
  if (result.exitCode != 0) return const [];
  return (result.stdout as String)
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .map((file) => p.posix.join(slugPath, file))
      .toList();
}

List<String> _conflictList(List<String> files) => [
  if (files.isNotEmpty) ...[
    '',
    'Conflicted files:',
    for (final f in files) '  $f',
  ],
];

List<String> _nextSteps(String branch, String base) => [
  'Next steps:',
  '1. Resolve the conflicts with the filesystem tool (paths above).',
  '2. Run git add, then git commit, with worktree=$branch.',
  '3. Run worktree-merge again to land $branch in $base.',
  'Or run worktree-merge with abort=true to abort the merge in the worktree.',
];

/// `git rev-list --count <args>` in [dir], or null on failure.
Future<int?> _countCommits(Directory dir, List<String> args) async {
  final result = await runGit(dir, ['rev-list', '--count', ...args]);
  if (result.exitCode != 0) return null;
  return int.tryParse((result.stdout as String).trim());
}

/// Trimmed stderr, or stdout when stderr is empty.
String _output(ProcessResult result) {
  final stderr = (result.stderr as String).trim();
  return stderr.isNotEmpty ? stderr : (result.stdout as String).trim();
}
