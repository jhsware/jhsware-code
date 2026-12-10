import 'dart:io';

import 'package:git/git.dart' hide runGit;
import 'package:mcp_dart/mcp_dart.dart';

import 'package:jhsware_code_shared_libs/shared_libs.dart';

import 'git_runner.dart';

/// Git operations handler.
///
/// Provides branch, merge, tag, remote, log, and diff operations
/// as methods returning [CallToolResult]. Staging lives in
/// `StagingOperations` (staging_operations.dart).
class GitOperations {
  /// The git repository root — used as CWD for all git commands.
  final Directory workingDir;

  /// The project directory — used for resolving relative paths and
  /// anchoring access control. May differ from [workingDir] in monorepos.
  final Directory projectDir;

  final List<String> allowedPaths;

  GitOperations({
    required this.workingDir,
    required this.projectDir,
    required this.allowedPaths,
  });

  /// Get git status.
  Future<CallToolResult> status() async {
    // In read-only mode every git command goes through the hardened runGit,
    // so the package:git check (its own, unhardened git call) is not used.
    final isGitDir = readOnlyGit
        ? (await runGit(workingDir, ['rev-parse', '--git-dir'])).exitCode == 0
        : await GitDir.isGitDir(workingDir.path);
    if (!isGitDir) {
      return textResult('Not a git repository: ${workingDir.path}');
    }

    final result = await runGit(workingDir, ['status', '--short', '--branch']);

    if (result.exitCode != 0) {
      return textResult('Error: ${result.stderr}');
    }

    final output = result.stdout as String;
    if (output.trim().isEmpty) {
      return textResult('Nothing to commit, working tree clean');
    }

    return textResult(output);
  }

  /// Create a new branch and switch to it.
  Future<CallToolResult> branchCreate(String? branch, String? from) async {
    if (requireString(branch, 'branch') case final error?) {
      return error;
    }

    final args = ['checkout', '-b', branch!];
    if (from != null && from.isNotEmpty) {
      args.add(from);
    }

    final result = await runGit(workingDir, args);

    if (result.exitCode != 0) {
      return textResult('Error creating branch: ${result.stderr}');
    }

    return textResult('Created and switched to branch: $branch');
  }

  /// List all branches.
  Future<CallToolResult> branchList() async {
    final result = await runGit(workingDir, ['branch', '-a', '-v']);

    if (result.exitCode != 0) {
      return textResult('Error: ${result.stderr}');
    }

    return textResult(result.stdout as String);
  }

  /// Switch to a branch.
  Future<CallToolResult> branchSwitch(String? branch) async {
    if (requireString(branch, 'branch') case final error?) {
      return error;
    }

    final result = await runGit(workingDir, ['checkout', branch!]);

    if (result.exitCode != 0) {
      return textResult('Error switching branch: ${result.stderr}');
    }

    return textResult('Switched to branch: $branch');
  }

  /// Merge a branch (always creates a merge commit, never fast-forward or rebase).
  ///
  /// This ensures proper merge history is maintained. If the current branch has
  /// no commits yet, an empty initial commit is created first to enable a proper merge.
  Future<CallToolResult> merge(String? branch) async {
    if (requireString(branch, 'branch') case final error?) {
      return error;
    }

    // Check if current branch has any commits
    final hasCommits = await _branchHasCommits();

    if (!hasCommits) {
      // Create an empty initial commit to enable proper merge
      final initResult = await runGit(workingDir, [
        'commit',
        '--allow-empty',
        '-m',
        'Initial commit (created for merge)',
      ]);

      if (initResult.exitCode != 0) {
        return textResult(
          'Error: Current branch has no commits and failed to create initial commit.\n'
          'Error: ${initResult.stderr}',
        );
      }
    }

    // Named in the result, so the caller sees which checkout was merged into.
    final current = await _currentBranchLabel();

    // Always use --no-ff to ensure a merge commit is created
    final args = ['merge', '--no-ff', branch!];

    final result = await runGit(workingDir, args);

    if (result.exitCode != 0) {
      final stderr = result.stderr as String;
      final stdout = result.stdout as String;

      if (stderr.contains('CONFLICT') || stdout.contains('CONFLICT')) {
        return textResult(
          'Merge conflict detected. Resolve conflicts and commit.\n\n$stdout\n$stderr',
        );
      }

      // Handle case where branches have unrelated histories
      if (stderr.contains('refusing to merge unrelated histories')) {
        final retryArgs = [
          'merge',
          '--no-ff',
          '--allow-unrelated-histories',
          branch,
        ];
        final retryResult = await runGit(workingDir, retryArgs);

        if (retryResult.exitCode != 0) {
          final retryStderr = retryResult.stderr as String;
          final retryStdout = retryResult.stdout as String;
          if (retryStderr.contains('CONFLICT') ||
              retryStdout.contains('CONFLICT')) {
            return textResult(
              'Merge conflict detected. Resolve conflicts and commit.\n\n$retryStdout\n$retryStderr',
            );
          }
          return textResult('Error merging: $retryStderr');
        }

        return textResult(
          'Merged $branch into $current (with unrelated histories)\n\n${retryResult.stdout}',
        );
      }

      return textResult('Error merging: $stderr');
    }

    return textResult('Merged $branch into $current\n\n${result.stdout}');
  }

  /// Check if the current branch has any commits.
  Future<bool> _branchHasCommits() async {
    final result = await runGit(workingDir, ['rev-parse', 'HEAD']);
    return result.exitCode == 0;
  }

  /// The branch that HEAD is on in [workingDir], for result texts;
  /// "current branch" when HEAD is detached.
  Future<String> _currentBranchLabel() async {
    final result = await runGit(workingDir, [
      'symbolic-ref',
      '--quiet',
      '--short',
      'HEAD',
    ]);
    final name = (result.stdout as String).trim();
    return result.exitCode == 0 && name.isNotEmpty ? name : 'current branch';
  }

  /// Create a tag.
  Future<CallToolResult> tagCreate(
    String? tag,
    String? message,
    bool annotated,
  ) async {
    if (requireString(tag, 'tag') case final error?) {
      return error;
    }

    final args = ['tag'];

    if (annotated || (message != null && message.isNotEmpty)) {
      args.add('-a');
      args.add(tag!);
      args.addAll(['-m', message ?? tag]);
    } else {
      args.add(tag!);
    }

    final result = await runGit(workingDir, args);

    if (result.exitCode != 0) {
      return textResult('Error creating tag: ${result.stderr}');
    }

    final tagType = annotated ? 'annotated tag' : 'tag';
    return textResult('Created $tagType: $tag');
  }

  /// List tags.
  Future<CallToolResult> tagList() async {
    final result = await runGit(workingDir, ['tag', '-l', '-n1']);

    if (result.exitCode != 0) {
      return textResult('Error: ${result.stderr}');
    }

    final output = result.stdout as String;
    if (output.trim().isEmpty) {
      return textResult('No tags');
    }

    return textResult(output);
  }

  /// List remotes with their URLs.
  ///
  /// Parses `git remote -v` into name + URL pairs. When a remote's fetch
  /// and push URLs are identical it is listed once; otherwise each role
  /// is labeled explicitly.
  Future<CallToolResult> remoteList() async {
    final result = await runGit(workingDir, ['remote', '-v']);

    if (result.exitCode != 0) {
      return textResult('Error: ${result.stderr}');
    }

    final output = result.stdout as String;
    if (output.trim().isEmpty) {
      return textResult('No remotes');
    }

    // Lines look like: "origin<TAB>git@host:user/repo.git (fetch)"
    final lineFormat = RegExp(r'^(\S+)\s+(\S+)\s+\((fetch|push)\)$');
    final fetchUrls = <String, String>{};
    final pushUrls = <String, String>{};

    for (final line in output.split('\n')) {
      final match = lineFormat.firstMatch(line.trim());
      if (match == null) continue;
      final name = match.group(1)!;
      final url = match.group(2)!;
      if (match.group(3) == 'fetch') {
        fetchUrls[name] = url;
      } else {
        pushUrls[name] = url;
      }
    }

    final names = {...fetchUrls.keys, ...pushUrls.keys};
    final buffer = StringBuffer();
    for (final name in names) {
      final fetch = fetchUrls[name];
      final push = pushUrls[name];
      if (fetch != null && (push == null || push == fetch)) {
        buffer.writeln('$name\t$fetch');
      } else if (fetch == null) {
        buffer.writeln('$name\t$push (push)');
      } else {
        buffer.writeln('$name\t$fetch (fetch)');
        buffer.writeln('$name\t$push (push)');
      }
    }

    return textResult(buffer.toString().trim());
  }

  /// Show commit log.
  Future<CallToolResult> log(int maxCount) async {
    final result = await runGit(workingDir, [
      'log',
      '--oneline',
      '--graph',
      '--decorate',
      '-n',
      maxCount.toString(),
    ]);

    if (result.exitCode != 0) {
      return textResult('Error: ${result.stderr}');
    }

    return textResult(result.stdout as String);
  }

  /// Show diff.
  ///
  /// When [target] is null, shows staged and unstaged changes (default behavior).
  /// When [target] is provided, runs `git diff <target>` which supports:
  /// - Branch name: e.g. `main` (compare working tree to that branch)
  /// - Commit range: e.g. `main..feature` (compare two refs)
  /// - Commit hash: e.g. `abc123` (compare working tree to that commit)
  Future<CallToolResult> diff({String? target}) async {
    if (target != null && target.isNotEmpty) {
      // Targeted diff: compare against branch, commit, or range
      final result = await runGit(workingDir, ['diff', target]);

      if (result.exitCode != 0) {
        return textResult('Error: ${result.stderr}');
      }

      final output = result.stdout as String;
      if (output.isEmpty) {
        return textResult('No differences');
      }

      return textResult(output);
    }

    // Default behavior: show staged + unstaged changes
    final stagedResult = await runGit(workingDir, ['diff', '--cached']);
    final unstagedResult = await runGit(workingDir, ['diff']);

    final output = StringBuffer();

    final unstaged = unstagedResult.stdout as String;
    if (unstaged.isNotEmpty) {
      output.writeln('=== Unstaged changes ===');
      output.writeln(unstaged);
    }

    final staged = stagedResult.stdout as String;
    if (staged.isNotEmpty) {
      output.writeln('=== Staged changes ===');
      output.writeln(staged);
    }

    if (output.isEmpty) {
      return textResult('No changes');
    }

    return textResult(output.toString());
  }
}
