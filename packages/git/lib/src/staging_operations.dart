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
}

/// Extract files argument from args map.
List<String>? getFilesArg(Map<String, dynamic>? args) {
  final files = args?['files'];
  if (files is List) {
    return files.cast<String>();
  }
  return null;
}
