import 'dart:io';
import 'package:path/path.dart';

/// Get absolute path from a relative path based on working directory
String getAbsolutePath(Directory workingDir, String path) {
  final projectRootPath = workingDir.absolute.path;
  final outp = path == '.' ? projectRootPath : '$projectRootPath/$path';
  return normalize(outp);
}

/// Dot segments that stay unreadable at any depth when dot-paths are
/// otherwise allowed (read-only mode).
const List<String> neverReadableDotSegments = ['.git', '.worktrees'];

/// Check if a path is hidden (starts with '.')
///
/// With [allowDotPaths] (read-only mode) only the segments in
/// [neverReadableDotSegments] make a path hidden, so `.github/workflows`
/// is visible but `.git/config` is not.
bool isHiddenPath(String path, {bool allowDotPaths = false}) {
  final segments = path.split('/');
  if (allowDotPaths) {
    return segments.any(neverReadableDotSegments.contains);
  }
  return segments.any((segment) => segment.startsWith('.'));
}

/// Check if a path is within any of the allowed paths.
/// Returns true if the path is exactly one of the allowed paths,
/// or is a child/descendant of any allowed path.
bool isAllowedPath(List<String> allowedPaths, String path) {
  final normalizedPath = normalize(path);

  return allowedPaths.any((String allowedRoot) {
    final normalizedRoot = normalize(allowedRoot);

    // Exact match
    if (normalizedPath == normalizedRoot) {
      return true;
    }

    // Check if path is a child of the allowed root
    // Ensure we match complete path segments (not partial names)
    // e.g., /lib should match /lib/models but NOT /library
    final rootWithSep = normalizedRoot.endsWith(separator)
        ? normalizedRoot
        : normalizedRoot + separator;

    return normalizedPath.startsWith(rootWithSep);
  });
}

/// Validate a relative path for safety
/// Returns null if valid, error message if invalid
///
/// With [allowDotPaths] (read-only mode) dot segments are accepted, except
/// those in [neverReadableDotSegments] (`.git`, `.worktrees`) at any depth.
String? validateRelativePath(String path, {bool allowDotPaths = false}) {
  if (path.startsWith('/')) {
    return 'No absolute paths allowed';
  }

  final segments = path.split('/');
  if (allowDotPaths) {
    if (segments.any(neverReadableDotSegments.contains)) {
      return 'No ${neverReadableDotSegments.join(' or ')} paths allowed';
    }
  } else if (segments.any((s) => s.startsWith('.') && s != '.')) {
    return 'No hidden files or directories allowed';
  }

  if (path.contains('..')) {
    return 'No parent directory traversal allowed';
  }

  return null;
}

/// Format allowed paths as relative paths for display in error messages.
///
/// Strips the [workingDir] prefix from each absolute allowed path to produce
/// user-friendly relative paths. Returns the formatted hint string.
String formatAllowedPathsHint(Directory workingDir, List<String> allowedPaths) {
  final relativePaths = getAllowedRelativePaths(workingDir, allowedPaths);
  return 'Allowed paths: ${relativePaths.join(', ')}';
}

/// Compute relative allowed paths from absolute allowed paths and working directory.
///
/// Returns a list of relative path strings suitable for display in error messages.
List<String> getAllowedRelativePaths(
  Directory workingDir,
  List<String> allowedPaths,
) {
  final prefix = '${workingDir.path}/';
  return allowedPaths.map((p) {
    return p.startsWith(prefix) ? p.substring(prefix.length) : p;
  }).toList();
}

/// Build an actionable hint when [rawPath] cannot be served for
/// [projectDir] but resolves inside a *different* registered project
/// directory.
///
/// The MCP tools take `path` relative to `project_dir`, and reject
/// absolute paths and `..` traversal outright. An agent that knows the
/// absolute location of a file in another registered project — a common
/// situation in multi-project sessions — would otherwise only be told
/// "No absolute paths allowed" followed by the allowed paths of the
/// *wrong* project, steering it further away from the correct call.
///
/// Returns:
/// - a hint naming the registered directory to pass as `project_dir`
///   (with the path respelled relative to it) when [rawPath] is absolute
///   or escapes [projectDir] via `..` and lands inside another entry of
///   [projectDirs];
/// - a hint suggesting the relative spelling when an absolute [rawPath]
///   points inside [projectDir] itself;
/// - null when no better call can be suggested (the caller should fall
///   through to its normal validation error).
String? crossProjectPathHint({
  required String rawPath,
  required String projectDir,
  required List<String> projectDirs,
}) {
  final projAbs = normalize(Directory(projectDir).absolute.path);

  String resolvedAbs;
  if (rawPath.startsWith('/')) {
    resolvedAbs = normalize(rawPath);
  } else if (rawPath.split('/').contains('..')) {
    resolvedAbs = normalize('$projAbs/$rawPath');
  } else {
    return null; // ordinary relative path — nothing to suggest
  }

  String relTo(String root) =>
      resolvedAbs == root ? '.' : resolvedAbs.substring(root.length + 1);

  bool within(String root) =>
      resolvedAbs == root || resolvedAbs.startsWith('$root$separator');

  if (within(projAbs)) {
    return 'Path resolves inside project_dir — pass it as a relative '
        'path: "${relTo(projAbs)}"';
  }

  for (final dir in projectDirs) {
    final dirAbs = normalize(Directory(dir).absolute.path);
    if (dirAbs == projAbs) continue;
    if (within(dirAbs)) {
      return 'Path is inside another registered project directory. Call '
          'again with project_dir="$dirAbs" and path="${relTo(dirAbs)}".';
    }
  }
  return null;
}
