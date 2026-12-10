import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:path/path.dart' as p;

/// The folder a call works in and the allowed paths that apply there, or
/// the [error] that refuses the call.
typedef FilesystemTarget = ({
  String projectDir,
  List<String> allowedPaths,
  String? error,
});

/// Where a call with `project_dir=`[requestedDir] works. [projectDir] is
/// the registered dir that `resolveProjectDirAlias` returned for it, and
/// [allowedPaths] are that project's allowed paths.
///
/// Normally that is [projectDir] with [allowedPaths], unchanged.
///
/// When [requestedDir] is a worktree path (`<repo>/.worktrees/<slug>` or a
/// folder below it) and the server is registered on the main checkout
/// ([aliasedWorktree]), the call works in that folder of the worktree, as
/// if the server were registered on it: `path` is relative to
/// [requestedDir], results are shown relative to it, and `.worktrees` paths
/// are refused. The allowed paths are those of the registered project,
/// mapped into the worktree, so the worktree has exactly the restrictions
/// of the main checkout. This is the same file that
/// `project_dir=<main checkout>` with `path=.worktrees/<slug>/<path>`
/// addresses.
///
/// Such a call never falls back to [projectDir]. It is refused when
/// [readOnly] (a read-only server reads only the folder it was started on),
/// when `.worktrees/<slug>` is not a git worktree of the registered
/// project's repository (the rules of [resolveToolPath]), or when
/// [requestedDir] is not an existing folder in it.
FilesystemTarget worktreeProjectDir({
  required String requestedDir,
  required String projectDir,
  required List<String> allowedPaths,
  required bool readOnly,
}) {
  FilesystemTarget refuse(String message) =>
      (projectDir: projectDir, allowedPaths: const [], error: message);

  final aliased = aliasedWorktree(
    requested: requestedDir,
    resolvedProjectDir: projectDir,
  );
  if (aliased == null) {
    return (projectDir: projectDir, allowedPaths: allowedPaths, error: null);
  }

  if (readOnly) {
    return refuse(
      readOnlyWorktreeProjectDirError(
        requestedDir: requestedDir,
        resolvedProjectDir: projectDir,
        aliased: aliased,
      ),
    );
  }

  const nothingDone =
      'Nothing was read or changed. Use the git tool operation '
      'worktree-list to see the worktrees.';

  // The same rules as for `.worktrees/<slug>/<sub>` from the main checkout:
  // an existing git worktree of this repository, and no hidden folders.
  final resolved = resolveToolPath(
    projectDir: projectDir,
    relPath: [
      worktreesDirName,
      aliased.slug,
      if (aliased.subPath != '.') ...p.split(aliased.subPath),
    ].join('/'),
    access: WorktreeAccess.read,
  );
  if (resolved.error case final error?) {
    return refuse(
      'project_dir "$requestedDir" is not a folder in a git worktree of '
      '"$projectDir": $error. $nothingDone',
    );
  }

  // resolveToolPath looked at `.worktrees/<slug>` in the repository root.
  // A `.worktrees` folder anywhere else is not that worktree.
  final repoRoot = findGitRoot(projectDir)!;
  if (!p.equals(aliased.root, p.join(repoRoot, aliased.relPath))) {
    return refuse(
      'project_dir "$requestedDir" is not inside a git worktree of '
      '"$projectDir": worktrees are at "${p.join(repoRoot, worktreesDirName)}". '
      '$nothingDone',
    );
  }

  final worktreeDir = resolved.absolutePath;
  if (FileSystemEntity.typeSync(worktreeDir) !=
      FileSystemEntityType.directory) {
    return refuse(
      'project_dir "$requestedDir" is not an existing folder in the git '
      'worktree ${aliased.relPath}. $nothingDone',
    );
  }

  return (
    projectDir: worktreeDir,
    allowedPaths: [
      for (final allowed in allowedPaths)
        ?remapAllowedPathIntoWorktree(
          repoRoot: repoRoot,
          worktreeRoot: aliased.root,
          allowed: allowed,
        ),
    ],
    error: null,
  );
}
