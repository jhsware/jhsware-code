/// Resolution of the optional runner `working_dir` argument.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'path_helpers.dart';
import 'project_dir_resolver.dart';
import 'worktree_paths.dart';

/// Resolve an optional [workingDir] relative to [projectDir].
///
/// Returns [projectDir] itself when [workingDir] is null or empty.
///
/// The path rules are the same as for the filesystem tool (see
/// [resolveToolPath]):
/// - A plain relative path resolves below [projectDir]. Absolute paths,
///   `..` and hidden segments are rejected.
/// - `.worktrees/<slug>` or `.worktrees/<slug>/<sub-dir>` runs inside the
///   git worktree that the git tool created. [projectDir] must be in the
///   main checkout. The path maps to
///   `<repoRoot>/.worktrees/<slug>/<projectRel>/<sub-dir>`, where
///   `<projectRel>` is [projectDir] relative to the repository root. Only
///   an existing worktree is accepted, and nothing is created.
///
/// Also rejects paths that escape the project's folder after
/// normalization, non-existent paths, and paths that are not directories.
///
/// Returns a record with either a resolved [Directory] or an error message.
({Directory? directory, String? error}) resolveWorkingDir(
  Directory projectDir,
  String? workingDir,
) {
  if (workingDir == null || workingDir.trim().isEmpty) {
    return (directory: projectDir, error: null);
  }

  final trimmed = workingDir.trim();

  // Same path rules as the filesystem tool: plain relative paths, or
  // `.worktrees/<slug>/<rest>` for an existing git worktree. `read` access:
  // a runner never creates `.worktrees` or `.worktrees/<slug>`, and the
  // worktree's project root (`.worktrees/<slug>`) is a valid working dir.
  final resolved = resolveToolPath(
    projectDir: projectDir.path,
    relPath: trimmed,
    access: WorktreeAccess.read,
  );
  if (resolved.error case final error?) {
    return (directory: null, error: 'working_dir: $error');
  }

  // Defence-in-depth: stay inside the project dir, or inside the project's
  // folder in the worktree (for sub-folder projects that folder is not
  // below projectDir).
  final base = resolved.baseDir;
  final resolvedAbs = resolved.absolutePath;
  if (!p.equals(resolvedAbs, base) && !p.isWithin(base, resolvedAbs)) {
    return (
      directory: null,
      error: 'working_dir must resolve inside project_dir',
    );
  }

  // Check the resolved path exists and is a directory
  final stat = FileStat.statSync(resolvedAbs);
  if (stat.type == FileSystemEntityType.notFound) {
    return (directory: null, error: 'working_dir does not exist: $trimmed');
  }
  if (stat.type != FileSystemEntityType.directory) {
    return (directory: null, error: 'working_dir is not a directory: $trimmed');
  }

  return (directory: Directory(resolvedAbs), error: null);
}

/// Error message when the caller passed a worktree-side [requested]
/// project_dir (`<root>/.worktrees/<slug>/...`) that was aliased to the
/// repository-side registered [resolvedProjectDir] (see
/// [resolveProjectDirAlias]). Running a command in [resolvedProjectDir]
/// would use the main checkout's files, not the worktree's. The message
/// gives the equivalent call: `project_dir=<resolvedProjectDir>` and
/// `working_dir=.worktrees/<slug>[/<sub>][/<workingDir>]`.
///
/// Returns null when [requested] is repository-side, or when
/// [resolvedProjectDir] is itself worktree-side (e.g. builder_server
/// sessions, which register the worktree path).
String? worktreeProjectDirMismatch({
  required String requested,
  required String resolvedProjectDir,
  String? workingDir,
}) {
  final normalized = p.normalize(p.absolute(requested));
  final canonical = stripWorktreeInfix(normalized);
  if (canonical == null) return null;
  if (stripWorktreeInfix(resolvedProjectDir) != null) return null;

  // The slug is the segment that stripWorktreeInfix removes together with
  // `.worktrees`.
  final segments = p.split(normalized);
  final slug = segments[segments.indexOf(worktreesDirName) + 1];

  // Where the request sits inside the project. Rule 3 of
  // resolveProjectDirAlias guarantees that [canonical] equals or is inside
  // [resolvedProjectDir]; fall back to the project root otherwise.
  var sub = p.relative(
    canonical,
    from: p.normalize(p.absolute(resolvedProjectDir)),
  );
  if (p.split(sub).first == '..') sub = '.';

  // Keep a plain relative working_dir; drop anything that would be refused.
  final extra = workingDir?.trim() ?? '';
  final suggested = p.normalize(
    p.joinAll([
      worktreesDirName,
      slug,
      sub,
      if (extra.isNotEmpty && validateRelativePath(extra) == null) extra,
    ]),
  );

  return 'project_dir "$requested" is inside git worktree "$slug", but '
      'this server is registered on the main checkout '
      '"$resolvedProjectDir". The command would run on the main '
      "checkout's files. Call again with "
      'project_dir="$resolvedProjectDir" and working_dir="$suggested".';
}
