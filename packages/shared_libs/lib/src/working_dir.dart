/// Resolution of the optional runner `working_dir` argument.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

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
