import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;

import 'package:jhsware_code_shared_libs/shared_libs.dart';

import 'git_runner.dart';

/// Resolve [files] to absolute paths and split them by access control.
///
/// Relative paths resolve against [projectDir] (not the git root), absolute
/// paths are normalized. Each path is checked with [isAllowedPath].
/// Returns the allowed absolute paths and the denied input paths (as given).
({List<String> allowed, List<String> denied}) resolveAllowedFiles(
  List<String> files,
  Directory projectDir,
  List<String> allowedPaths,
) {
  final allowed = <String>[];
  final denied = <String>[];

  for (final file in files) {
    final absPath = p.isAbsolute(file)
        ? p.normalize(file)
        : p.normalize(p.join(projectDir.path, file));

    if (isAllowedPath(allowedPaths, absPath)) {
      allowed.add(absPath);
    } else {
      denied.add(file);
    }
  }

  return (allowed: allowed, denied: denied);
}

/// Staging operations handler (index manipulation).
///
/// Paths are resolved against [projectDir] and filtered by [allowedPaths]
/// before they are passed to git as absolute paths.
class StagingOperations {
  /// The git repository root — used as CWD for all git commands.
  final Directory workingDir;

  /// The project directory — used for resolving relative paths and
  /// anchoring access control. May differ from [workingDir] in monorepos.
  final Directory projectDir;

  final List<String> allowedPaths;

  StagingOperations({
    required this.workingDir,
    required this.projectDir,
    required this.allowedPaths,
  });

  /// Stage files.
  Future<CallToolResult> add(List<String>? files, {bool all = false}) async {
    if (all) {
      final statusResult = await runGit(workingDir, ['status', '--porcelain']);
      if (statusResult.exitCode != 0) {
        return textResult('Error getting status: ${statusResult.stderr}');
      }

      final statusOutput = statusResult.stdout as String;
      if (statusOutput.trim().isEmpty) {
        return textResult('Nothing to stage');
      }

      final absFilesToAdd = <String>[];
      final deniedFiles = <String>[];

      for (final line in statusOutput.split('\n')) {
        if (line.length < 3) continue;

        var fileName = line.substring(3);

        if (fileName.contains(' -> ')) {
          fileName = fileName.split(' -> ').last;
        }

        if (fileName.startsWith('"') && fileName.endsWith('"')) {
          fileName = fileName.substring(1, fileName.length - 1);
        }

        // Porcelain paths are relative to git root (workingDir)
        final absPath = p.normalize(p.join(workingDir.path, fileName));

        if (isAllowedPath(allowedPaths, absPath)) {
          absFilesToAdd.add(absPath);
        } else {
          deniedFiles.add(p.relative(absPath, from: projectDir.path));
        }
      }

      if (absFilesToAdd.isEmpty) {
        final msg = deniedFiles.isNotEmpty
            ? 'No files to stage. The following files are outside allowed paths:\n  ${deniedFiles.join('\n  ')}'
            : 'Nothing to stage';
        return textResult(msg);
      }

      final result = await runGit(workingDir, [
        'add',
        '--verbose',
        ...absFilesToAdd,
      ]);

      if (result.exitCode != 0) {
        return textResult('Error staging files: ${result.stderr}');
      }

      final output = StringBuffer();
      final verboseOutput = (result.stderr as String).trim();
      if (verboseOutput.isNotEmpty) {
        output.writeln(verboseOutput);
      }
      output.writeln('Staged ${absFilesToAdd.length} file(s)');

      if (deniedFiles.isNotEmpty) {
        output.writeln('');
        output.writeln('Skipped (outside allowed paths):');
        for (final f in deniedFiles) {
          output.writeln('  - $f');
        }
      }

      return textResult(output.toString().trim());
    }

    if (files == null || files.isEmpty) {
      return validationError(
        'files',
        'files is required. Use ["."] to stage all allowed files, or set all=true.',
      );
    }

    if (files.contains('.')) {
      return add(null, all: true);
    }

    final (allowed: absFilesToAdd, denied: deniedFiles) = resolveAllowedFiles(
      files,
      projectDir,
      allowedPaths,
    );

    if (absFilesToAdd.isEmpty) {
      return validationError(
        'files',
        'None of the specified files are within allowed paths.\n'
            'Denied: ${deniedFiles.join(", ")}\n\n'
            'Allowed paths:\n  ${allowedPaths.join('\n  ')}',
      );
    }

    // Pass absolute paths to git so CWD doesn't affect resolution
    final result = await runGit(workingDir, [
      'add',
      '--verbose',
      ...absFilesToAdd,
    ]);

    if (result.exitCode != 0) {
      return textResult('Error staging files: ${result.stderr}');
    }

    final output = StringBuffer();
    final verboseOutput = (result.stderr as String).trim();
    if (verboseOutput.isNotEmpty) {
      output.writeln(verboseOutput);
    }
    output.writeln(
      'Staged files: ${absFilesToAdd.map((f) => p.relative(f, from: projectDir.path)).join(", ")}',
    );

    if (deniedFiles.isNotEmpty) {
      output.writeln('');
      output.writeln(
        'Skipped (outside allowed paths): ${deniedFiles.join(", ")}',
      );
    }

    return textResult(output.toString().trim());
  }

  /// Unstage files, keeping working tree changes.
  ///
  /// Only the index is changed: `git restore --staged` when HEAD exists,
  /// `git rm --cached` in a repository without commits. Working tree
  /// content is never touched. `files: ["."]` is the same as `all: true`.
  Future<CallToolResult> unstage(
    List<String>? files, {
    bool all = false,
  }) async {
    final unstageAll = all || (files?.contains('.') ?? false);
    if (!unstageAll && (files == null || files.isEmpty)) {
      return validationError(
        'files',
        'files is required. Use ["."] to unstage all allowed files, or set all=true.',
      );
    }

    final hasHead = await _hasHead();

    if (unstageAll) {
      // Without HEAD every index entry is newly added, so list the index.
      final listResult = await runGit(
        workingDir,
        hasHead
            ? ['diff', '--cached', '--name-only', '--no-renames', '-z']
            : ['ls-files', '-z', '--cached'],
      );
      if (listResult.exitCode != 0) {
        return textResult('Error listing staged files: ${listResult.stderr}');
      }

      final staged = (listResult.stdout as String)
          .split('\x00')
          .where((f) => f.isNotEmpty)
          .toSet();
      final absFilesToUnstage = <String>[];
      final deniedFiles = <String>[];

      for (final fileName in staged) {
        // Paths are relative to the git root (workingDir)
        final absPath = p.normalize(p.join(workingDir.path, fileName));
        if (isAllowedPath(allowedPaths, absPath)) {
          absFilesToUnstage.add(absPath);
        } else {
          deniedFiles.add(p.relative(absPath, from: projectDir.path));
        }
      }

      if (absFilesToUnstage.isEmpty) {
        final msg = deniedFiles.isNotEmpty
            ? 'No files to unstage. The following files are outside allowed paths:\n  ${deniedFiles.join('\n  ')}'
            : 'Nothing to unstage';
        return textResult(msg);
      }

      if (await _unstagePaths(absFilesToUnstage, hasHead) case final error?) {
        return error;
      }

      final output = StringBuffer()
        ..writeln('Unstaged files: ${_relativeToProject(absFilesToUnstage)}');
      if (deniedFiles.isNotEmpty) {
        output.writeln('');
        output.writeln('Skipped (outside allowed paths):');
        for (final f in deniedFiles) {
          output.writeln('  - $f');
        }
      }
      return textResult(output.toString().trim());
    }

    final (allowed: absFilesToUnstage, denied: deniedFiles) =
        resolveAllowedFiles(files!, projectDir, allowedPaths);

    if (absFilesToUnstage.isEmpty) {
      return validationError(
        'files',
        'None of the specified files are within allowed paths.\n'
            'Denied: ${deniedFiles.join(", ")}\n\n'
            'Allowed paths:\n  ${allowedPaths.join('\n  ')}',
      );
    }

    if (await _unstagePaths(absFilesToUnstage, hasHead) case final error?) {
      return error;
    }

    final output = StringBuffer()
      ..writeln('Unstaged files: ${_relativeToProject(absFilesToUnstage)}');
    if (deniedFiles.isNotEmpty) {
      output.writeln('');
      output.writeln(
        'Skipped (outside allowed paths): ${deniedFiles.join(", ")}',
      );
    }
    return textResult(output.toString().trim());
  }

  /// Whether the repository has at least one commit (HEAD resolves).
  Future<bool> _hasHead() async {
    final result = await runGit(workingDir, [
      'rev-parse',
      '--verify',
      '-q',
      'HEAD',
    ]);
    return result.exitCode == 0;
  }

  /// Remove [absPaths] from the index only. Returns an error result on
  /// failure, otherwise null.
  Future<CallToolResult?> _unstagePaths(
    List<String> absPaths,
    bool hasHead,
  ) async {
    final result = await runGit(
      workingDir,
      hasHead
          ? ['restore', '--staged', '--', ...absPaths]
          : ['rm', '--cached', '-r', '--quiet', '--', ...absPaths],
    );
    if (result.exitCode != 0) {
      return textResult('Error unstaging files: ${result.stderr}');
    }
    return null;
  }

  String _relativeToProject(List<String> absPaths) =>
      absPaths.map((f) => p.relative(f, from: projectDir.path)).join(', ');
}

/// Extract files argument from args map.
List<String>? getFilesArg(Map<String, dynamic>? args) {
  final files = args?['files'];
  if (files is List) {
    return files.cast<String>();
  }
  return null;
}
