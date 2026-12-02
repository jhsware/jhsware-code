/// Symbolic-link aware path checks for the read-only tools.
///
/// A path is checked as a string first ([validateRelativePath],
/// [isAllowedPath]); in read-only mode the tools also resolve it on disk,
/// so a link committed in a project cannot reach anything outside it.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'path_helpers.dart';

/// Reason given when a path resolves outside the project or allowed paths.
const String linksNotFollowedReason =
    'links outside the project are not followed';

/// The real location of [path], with every symbolic link resolved.
///
/// A path that does not exist (yet) is resolved through its nearest
/// existing ancestor, so `link-to-outside/missing.txt` still resolves
/// outside. Returns null when an existing entry cannot be resolved: a
/// broken link or a link loop.
String? resolveRealPath(String path) {
  var current = p.normalize(p.absolute(path));
  final missing = <String>[];
  while (true) {
    final type = FileSystemEntity.typeSync(current, followLinks: false);
    if (type != FileSystemEntityType.notFound) {
      try {
        final real = File(current).resolveSymbolicLinksSync();
        return p.normalize(p.joinAll([real, ...missing.reversed]));
      } on FileSystemException {
        return null;
      }
    }
    final parent = p.dirname(current);
    if (parent == current) {
      return p.normalize(p.joinAll([current, ...missing.reversed]));
    }
    missing.add(p.basename(current));
    current = parent;
  }
}

/// Whether the real location of [absolutePath] is one of [roots] or lies
/// inside one of them, with links resolved on both sides.
bool realPathInside(String absolutePath, List<String> roots) {
  final real = resolveRealPath(absolutePath);
  if (real == null) return false;
  return roots.any((root) => _isSameOrWithin(_realRoot(root), real));
}

/// Error message when [absolutePath] may not be read by a read-only tool,
/// or null when it may.
///
/// Refused: a path whose real location (links resolved) is outside
/// [projectDir] or outside every entry of [allowedPaths]; one that resolves
/// into `.git` or `.worktrees` of the project; and one that cannot be
/// resolved (broken link, link loop). [shownPath] is the caller's spelling
/// of the path, used in the message.
String? readOnlyRealPathError(
  String absolutePath, {
  required String projectDir,
  required List<String> allowedPaths,
  required String shownPath,
}) {
  final real = resolveRealPath(absolutePath);
  if (real == null) {
    return '$shownPath could not be resolved (broken or looping symbolic '
        'link)';
  }
  final realProject = _realRoot(projectDir);
  if (!_isSameOrWithin(realProject, real)) {
    return '$shownPath resolves outside the project: $linksNotFollowedReason';
  }
  if (!allowedPaths.any((a) => _isSameOrWithin(_realRoot(a), real))) {
    return '$shownPath resolves outside the allowed paths: '
        '$linksNotFollowedReason';
  }
  final relative = p.relative(real, from: realProject);
  if (isHiddenPath(relative, allowDotPaths: true)) {
    return '$shownPath resolves into '
        '${neverReadableDotSegments.join(' or ')}, which are not readable';
  }
  return null;
}

String _realRoot(String root) => resolveRealPath(root) ?? p.normalize(root);

bool _isSameOrWithin(String root, String path) =>
    path == root || p.isWithin(root, path);
