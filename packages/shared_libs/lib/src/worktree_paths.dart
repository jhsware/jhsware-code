/// Resolution of tool paths that may address a git worktree as
/// `.worktrees/<slug>/<rest>`.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'git_root.dart';
import 'path_helpers.dart';
import 'project_dir_resolver.dart';

/// Whether a tool path is resolved for reading or for writing.
enum WorktreeAccess { read, write }

final RegExp _slugPattern = RegExp(r'^[A-Za-z0-9._-]+$');

/// Result of resolving a tool path that may address a git worktree.
///
/// When [error] is null, operate on [absolutePath] and check
/// [permissionPath] against the registered project's allowed paths.
class ResolvedToolPath {
  /// Real path on disk.
  final String absolutePath;

  /// Path to check against the allowed paths. For a worktree path this is
  /// the matching path in the main checkout (`<projectDir>/<rest>`), so a
  /// worktree has exactly the same restrictions as the main checkout.
  final String permissionPath;

  /// Non-null when the path addresses a worktree.
  final String? worktreeSlug;

  /// Non-null when the path must be refused.
  final String? error;

  /// True when the caller's path starts with `.worktrees`.
  final bool isWorktreePath;

  /// Directory that [absolutePath] is relative to: the project dir, or the
  /// project's folder inside the worktree.
  final String baseDir;

  /// Whether [error] comes from the plain relative-path rules, where the
  /// allowed-paths hint helps the caller.
  final bool _errorNeedsHint;

  const ResolvedToolPath._({
    this.absolutePath = '',
    this.permissionPath = '',
    this.worktreeSlug,
    this.error,
    this.isWorktreePath = false,
    this.baseDir = '',
    bool errorNeedsHint = false,
  }) : _errorNeedsHint = errorNeedsHint;

  factory ResolvedToolPath._error(
    String message, {
    bool isWorktreePath = true,
    bool needsHint = false,
  }) => ResolvedToolPath._(
    error: message,
    isWorktreePath: isWorktreePath,
    errorNeedsHint: needsHint,
  );

  /// [error] with [hint] appended when the hint is useful.
  String errorMessage(String hint) =>
      _errorNeedsHint ? '$error. $hint' : error!;

  /// [absolute] (a path below [baseDir]) relative to [baseDir]. Apply
  /// hidden-path filtering to this value.
  String relativeToBase(String absolute) =>
      p.relative(p.normalize(absolute), from: baseDir);

  /// The tool-facing spelling of [relativeToBase]: unchanged for normal
  /// paths, `.worktrees/<slug>/<rel>` for worktree paths.
  String displayPath(String relativeToBase) {
    final slug = worktreeSlug;
    if (slug == null) return relativeToBase;
    final prefix = '$worktreesDirName/$slug';
    return relativeToBase == '.' ? prefix : '$prefix/$relativeToBase';
  }
}

/// Resolve the caller-supplied [relPath] for the registered [projectDir].
///
/// Normal paths keep the plain rules ([validateRelativePath]). A path that
/// starts with `.worktrees` addresses a git worktree created by the git
/// tool, as `.worktrees/<slug>/<rest>`, where `<rest>` is the same
/// project-relative path used in the main checkout. Only an existing git
/// worktree is accepted, and writes need a non-empty `<rest>`, so the
/// `.worktrees` folder and its direct sub-folders are never created or
/// changed here.
///
/// With [readOnly] (a tool started with `--read-only`) there is no worktree
/// addressing: dot-paths are accepted except `.git` and `.worktrees` at any
/// depth ([validateRelativePath] with `allowDotPaths`). Symbolic links are
/// not resolved here; check the result with `readOnlyRealPathError`.
ResolvedToolPath resolveToolPath({
  required String projectDir,
  required String relPath,
  required WorktreeAccess access,
  bool readOnly = false,
}) {
  final projectAbs = p.normalize(p.absolute(projectDir));
  final rawSegments = relPath.split('/');

  // 1. Normal path: today's rules (dot-paths allowed in read-only mode).
  if (readOnly || rawSegments.first != worktreesDirName) {
    final pathError = validateRelativePath(relPath, allowDotPaths: readOnly);
    if (pathError != null) {
      return ResolvedToolPath._error(
        pathError,
        isWorktreePath: false,
        needsHint: true,
      );
    }
    final abs = p.normalize(p.join(projectAbs, relPath));
    return ResolvedToolPath._(
      absolutePath: abs,
      permissionPath: abs,
      baseDir: projectAbs,
    );
  }

  // 2. A session registered on a worktree must not nest worktrees.
  if (stripWorktreeInfix(projectAbs) != null) {
    return ResolvedToolPath._error(
      '$worktreesDirName paths are not available when project_dir is a '
      'worktree; use paths relative to project_dir',
    );
  }

  // 3. The project must be in the main checkout of a git repository.
  final repoRoot = findGitRoot(projectAbs);
  if (repoRoot == null || !_isDirectory(p.join(repoRoot, '.git'))) {
    return ResolvedToolPath._error(
      '$worktreesDirName paths need project_dir to be inside the main '
      'checkout of a git repository',
    );
  }

  // 4. Segment count rules.
  final segments = [
    for (final s in rawSegments.skip(1))
      if (s.isNotEmpty) s,
  ];
  if (segments.isEmpty) {
    return ResolvedToolPath._error(
      access == WorktreeAccess.write
          ? _managedByGitTool
          : 'List worktrees with the git tool operation worktree-list',
    );
  }
  final slug = segments.first;
  final rest = segments.skip(1).join('/');
  if (rest.isEmpty && access == WorktreeAccess.write) {
    return ResolvedToolPath._error(_managedByGitTool);
  }

  // 5. The slug must name an existing git worktree inside `.worktrees`.
  final slugError = _validateWorktreeSlug(repoRoot, slug);
  if (slugError != null) return ResolvedToolPath._error(slugError);

  // 6. `<rest>` follows the plain relative-path rules.
  if (rest.isNotEmpty) {
    final restError = validateRelativePath(rest);
    if (restError != null) {
      return ResolvedToolPath._error(restError, needsHint: true);
    }
  }

  // 7. Map to the worktree and to the canonical permission path.
  final projectRel = p.relative(projectAbs, from: repoRoot);
  final baseDir = p.normalize(
    p.join(repoRoot, worktreesDirName, slug, projectRel),
  );
  return ResolvedToolPath._(
    absolutePath: p.normalize(p.join(baseDir, rest)),
    permissionPath: p.normalize(p.join(projectAbs, rest)),
    worktreeSlug: slug,
    isWorktreePath: true,
    baseDir: baseDir,
  );
}

/// [allowed] (an allowed path in the main checkout at [repoRoot]) mapped
/// into the worktree at [worktreeRoot], or null when it is outside
/// [repoRoot]: such a path cannot address files in the worktree.
///
/// A tool that works inside a worktree with the registered project's
/// allowed paths checks worktree paths against the remapped list, so the
/// worktree has exactly the restrictions of the main checkout.
String? remapAllowedPathIntoWorktree({
  required String repoRoot,
  required String worktreeRoot,
  required String allowed,
}) {
  final normalized = p.normalize(p.absolute(allowed));
  if (p.equals(normalized, repoRoot)) return worktreeRoot;
  if (!p.isWithin(repoRoot, normalized)) return null;
  return p.join(worktreeRoot, p.relative(normalized, from: repoRoot));
}

const String _managedByGitTool =
    'Worktrees are created and removed with the git tool '
    '(worktree-create / worktree-remove)';

/// Error message when [slug] is not an existing git worktree directly
/// under `<repoRoot>/.worktrees`, or null when it is.
String? _validateWorktreeSlug(String repoRoot, String slug) {
  if (slug == '.' || slug == '..' || !_slugPattern.hasMatch(slug)) {
    return 'Invalid worktree name "$slug"';
  }
  final worktreesDir = p.join(repoRoot, worktreesDirName);
  final slugDir = p.join(worktreesDir, slug);
  final type = FileSystemEntity.typeSync(slugDir);
  if (type == FileSystemEntityType.notFound) {
    return 'Worktree "$slug" does not exist; create it with git '
        'worktree-create';
  }
  if (type != FileSystemEntityType.directory) {
    return '$worktreesDirName/$slug is not a git worktree';
  }
  try {
    final realRoot = Directory(worktreesDir).resolveSymbolicLinksSync();
    final realSlug = Directory(slugDir).resolveSymbolicLinksSync();
    if (!p.isWithin(realRoot, realSlug)) {
      return '$worktreesDirName/$slug resolves outside $worktreesDirName';
    }
  } on FileSystemException {
    return '$worktreesDirName/$slug could not be resolved';
  }
  final gitType = FileSystemEntity.typeSync(
    p.join(slugDir, '.git'),
    followLinks: false,
  );
  if (gitType != FileSystemEntityType.file) {
    return '$worktreesDirName/$slug is not a git worktree';
  }
  return null;
}

bool _isDirectory(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) ==
    FileSystemEntityType.directory;
