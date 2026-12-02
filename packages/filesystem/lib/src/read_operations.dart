import 'dart:convert';
import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';

import 'package:jhsware_code_shared_libs/shared_libs.dart';

/// File read operations handler.
///
/// Provides methods for listing, reading, and searching files.
///
/// With [readOnly] (server started with `--read-only`): dot-paths are
/// readable except `.git` and `.worktrees`, there is no `.worktrees/<slug>`
/// addressing, and every path is resolved on disk: one whose real location
/// is outside the project or its allowed paths is refused, and listing and
/// search never follow a link out of the project.
class FileReadOperations {
  final Directory workingDir;
  final List<String> allowedPaths;
  final bool readOnly;

  FileReadOperations({
    required this.workingDir,
    required this.allowedPaths,
    this.readOnly = false,
  });

  /// Allowed paths formatted as relative paths for error messages.
  late final String _allowedPathsHint = formatAllowedPathsHint(
    workingDir,
    allowedPaths,
  );

  /// Resolve [path] for reading and check it against the allowed paths.
  ///
  /// Returns the resolved path and an error message, which is null when
  /// the path may be read. Worktree paths (`.worktrees/<slug>/<rest>`) are
  /// checked against the matching path in the main checkout.
  (ResolvedToolPath, String?) _resolve(String path) {
    final resolved = resolveToolPath(
      projectDir: workingDir.path,
      relPath: path,
      access: WorktreeAccess.read,
      readOnly: readOnly,
    );
    if (resolved.error != null) {
      return (resolved, resolved.errorMessage(_allowedPathsHint));
    }
    if (!isAllowedPath(allowedPaths, resolved.permissionPath)) {
      return (resolved, 'Not allowed for: $path. $_allowedPathsHint');
    }
    if (readOnly) {
      final linkError = _realPathError(resolved.absolutePath, path);
      if (linkError != null) return (resolved, linkError);
    }
    return (resolved, null);
  }

  /// Read-only mode: why [absolutePath] (shown as [shownPath]) may not be
  /// read once symbolic links are resolved, or null.
  String? _realPathError(String absolutePath, String shownPath) =>
      readOnlyRealPathError(
        absolutePath,
        projectDir: workingDir.path,
        allowedPaths: allowedPaths,
        shownPath: shownPath,
      );

  /// Whether [relPath] is left out of listings and search results.
  bool _isHidden(String relPath) =>
      isHiddenPath(relPath, allowDotPaths: readOnly);

  /// List content recursively.
  Future<CallToolResult> listContent(String path) async {
    final (resolved, pathError) = _resolve(path);
    if (pathError != null) {
      return validationError('path', pathError);
    }

    final directory = Directory(resolved.absolutePath);
    if (!await directory.exists()) {
      return notFoundError('Directory', path);
    }

    // In read-only mode links are listed, never descended into, and never
    // stat'ed when they lead out of the project.
    final followLinks = !readOnly;
    final List<FileSystemEntity> allContents = await directory
        .list(followLinks: followLinks)
        .toList();
    final output = <String>[];

    while (allContents.isNotEmpty) {
      final List<FileSystemEntity> currentBatch = List.from(allContents);
      allContents.clear();

      final futures = currentBatch.map((item) async {
        final relPath = resolved.relativeToBase(item.path);

        // Omit hidden files, and do not descend into hidden directories
        // (such as .worktrees).
        if (_isHidden(relPath)) return '';

        final shown = resolved.displayPath(relPath);
        if (item is Link) {
          if (_realPathError(item.path, shown) != null) {
            return '$shown -- type: link (not followed: '
                '$linksNotFollowedReason)';
          }
          final stat = await item.stat();
          return '$shown -- size: ${stat.size}; type: link to ${stat.type}';
        }

        final stat = await item.stat();
        if (stat.type == FileSystemEntityType.directory) {
          allContents.addAll(
            await Directory(item.path).list(followLinks: followLinks).toList(),
          );
        }
        return '$shown -- size: ${stat.size}; '
            'type: ${stat.type}';
      });
      output.addAll(await Future.wait(futures));
    }

    final filtered = output.where((s) => s.isNotEmpty).toList();
    return textResult(
      filtered.isEmpty ? 'Directory is empty' : filtered.join('\n'),
    );
  }

  /// Read a single file with line numbers.
  ///
  /// Optionally accepts [startLine] and [endLine] (1-indexed, inclusive)
  /// to return only a specific line range. Line numbers in the output
  /// reflect the original file positions.
  Future<CallToolResult> readFile(
    String path, {
    int? startLine,
    int? endLine,
  }) async {
    final (resolved, pathError) = _resolve(path);
    if (pathError != null) {
      return validationError('path', pathError);
    }

    final file = File(resolved.absolutePath);
    if (!await file.exists()) {
      return notFoundError('File', path);
    }

    // Validate line range parameters
    if (startLine != null && startLine < 1) {
      return validationError('startLine', 'startLine must be >= 1');
    }
    if (endLine != null && endLine < 1) {
      return validationError('endLine', 'endLine must be >= 1');
    }
    if (endLine != null && startLine == null) {
      return validationError('endLine', 'endLine requires startLine');
    }
    if (startLine != null && endLine != null && endLine < startLine) {
      return validationError('endLine', 'endLine must be >= startLine');
    }

    final content = await file.readAsString();
    final normalized = normalizeLineEndings(content);

    if (startLine == null) {
      // No line range — return full file (existing behavior)
      return textResult(addLineNumbers(normalized));
    }

    // Line range requested — slice the content
    final lines = normalized.split('\n');

    if (startLine > lines.length) {
      return validationError(
        'startLine',
        'startLine ($startLine) exceeds file length (${lines.length} lines)',
      );
    }

    // Clamp endLine to file length
    final actualEndLine = endLine == null
        ? lines.length
        : endLine.clamp(1, lines.length);

    final slicedLines = lines.sublist(startLine - 1, actualEndLine);
    final slicedContent = slicedLines.join('\n');

    return textResult(
      addLineNumbers(slicedContent, startLineNumber: startLine),
    );
  }

  /// Read multiple files.
  Future<CallToolResult> readFiles(List<String> paths) async {
    final output = <String>[];

    for (final path in paths) {
      final trimmedPath = path.trim();
      final (resolved, pathError) = _resolve(trimmedPath);
      if (pathError != null) {
        output.add('$trimmedPath: Error: $pathError');
        continue;
      }

      final file = File(resolved.absolutePath);
      if (!await file.exists()) {
        output.add('$trimmedPath: Error: File not found');
        continue;
      }

      final content = await file.readAsString();
      final normalized = normalizeLineEndings(content);
      output.addAll(['$trimmedPath:', addLineNumbers(normalized), '']);
    }

    return textResult(output.join('\n'));
  }

  /// Search for text pattern in files.
  Future<CallToolResult> searchText(
    String path,
    String? pattern,
    String? filePattern,
    bool caseSensitive,
  ) async {
    if (requireString(pattern, 'pattern') case final error?) {
      return error;
    }

    final (resolved, pathError) = _resolve(path);
    if (pathError != null) {
      return validationError('path', pathError);
    }

    final directory = Directory(resolved.absolutePath);
    if (!await directory.exists()) {
      return notFoundError('Directory', path);
    }

    // Validate regex
    RegExp regex;
    try {
      regex = RegExp(pattern!, caseSensitive: caseSensitive);
    } catch (e) {
      return validationError('pattern', 'Invalid regex pattern: $e');
    }

    // Try grep first, fall back to Dart
    try {
      return await _searchWithGrep(
        resolved,
        pattern,
        filePattern,
        caseSensitive,
      );
    } catch (e) {
      return await _searchWithDart(resolved, regex, filePattern);
    }
  }

  Future<CallToolResult> _searchWithGrep(
    ResolvedToolPath resolved,
    String pattern,
    String? filePattern,
    bool caseSensitive,
  ) async {
    final args = <String>[
      '-r',
      '-n',
      '-E',
      '--include=${filePattern ?? '*'}',
      // Results under .worktrees are hidden anyway; do not walk them.
      if (!resolved.isWorktreePath) '--exclude-dir=$worktreesDirName',
      // Read-only mode walks dot-folders, but never .git.
      if (readOnly) '--exclude-dir=.git',
      if (!caseSensitive) '-i',
      // Read-only mode: the pattern is always a pattern, never an option
      // (such as -f <file outside the project> or -R).
      if (readOnly) '-e',
      pattern,
      resolved.absolutePath,
    ];

    final result = await Process.run('grep', args);

    if (result.exitCode != 0 && result.exitCode != 1) {
      throw Exception('grep failed: ${result.stderr}');
    }

    final stdout = result.stdout as String;
    if (stdout.isEmpty) {
      return textResult('[]');
    }

    final matches = <Map<String, dynamic>>[];
    final lines = stdout.split('\n');

    for (final line in lines) {
      if (line.isEmpty) continue;

      final firstColonIdx = line.indexOf(':');
      if (firstColonIdx == -1) continue;

      final afterFirstColon = line.substring(firstColonIdx + 1);
      final secondColonIdx = afterFirstColon.indexOf(':');
      if (secondColonIdx == -1) continue;

      final filePath = line.substring(0, firstColonIdx);
      final lineNumStr = afterFirstColon.substring(0, secondColonIdx);
      final content = afterFirstColon.substring(secondColonIdx + 1);

      final lineNum = int.tryParse(lineNumStr);
      if (lineNum == null) continue;

      final relPath = resolved.relativeToBase(filePath);
      if (_isHidden(relPath)) continue;
      // Read-only mode: drop a match reached through a link out of the
      // project, whichever links this grep follows.
      if (readOnly && _realPathError(filePath, relPath) != null) continue;

      matches.add({
        'file': resolved.displayPath(relPath),
        'line': lineNum,
        'content': content.trim(),
      });
    }

    return textResult(jsonEncode(matches));
  }

  Future<CallToolResult> _searchWithDart(
    ResolvedToolPath resolved,
    RegExp regex,
    String? filePattern,
  ) async {
    final fileRegex = filePattern != null ? globToRegex(filePattern) : null;
    final matches = <Map<String, dynamic>>[];

    // Walk by hand so hidden directories (such as .worktrees) are skipped
    // rather than walked and filtered afterwards.
    final pending = <Directory>[Directory(resolved.absolutePath)];
    while (pending.isNotEmpty) {
      final dir = pending.removeAt(0);
      await for (final entity in dir.list(followLinks: false)) {
        final relPath = resolved.relativeToBase(entity.path);
        if (_isHidden(relPath)) continue;

        if (entity is Directory) {
          pending.add(entity);
          continue;
        }
        if (entity is! File) continue;

        final fileName = entity.path.split('/').last;
        if (fileRegex != null && !fileRegex.hasMatch(fileName)) continue;

        try {
          final content = await entity.readAsString();
          final lines = content.split('\n');

          for (var i = 0; i < lines.length; i++) {
            if (regex.hasMatch(lines[i])) {
              matches.add({
                'file': resolved.displayPath(relPath),
                'line': i + 1,
                'content': lines[i].trim(),
              });
            }
          }
        } catch (e) {
          // Skip binary files
          continue;
        }
      }
    }

    return textResult(jsonEncode(matches));
  }
}

/// Convert a glob pattern to a regular expression.
RegExp globToRegex(String glob) {
  final buffer = StringBuffer('^');
  for (var i = 0; i < glob.length; i++) {
    final c = glob[i];
    switch (c) {
      case '*':
        buffer.write('.*');
        break;
      case '?':
        buffer.write('.');
        break;
      case '.':
      case '(':
      case ')':
      case '[':
      case ']':
      case '{':
      case '}':
      case '^':
      case r'$':
      case '|':
      case r'\':
      case '+':
        buffer.write('\\$c');
        break;
      default:
        buffer.write(c);
    }
  }
  buffer.write(r'$');
  return RegExp(buffer.toString());
}
