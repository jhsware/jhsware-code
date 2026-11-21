/// Detection of a git worktree checkout that has no pub package config of
/// its own.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'project_dir_resolver.dart';

/// The innermost worktree checkout root containing [path]:
/// `<root>/.worktrees/<slug>` for any path of the form
/// `<root>/.worktrees/<slug>/<rest>` (`<rest>` may be empty).
///
/// Worktrees can be nested (`.worktrees/a/.worktrees/b`); the last
/// `.worktrees/<slug>` pair wins, because that is the checkout the path
/// actually belongs to.
///
/// Returns null for repository-side paths. Matching is segment-exact:
/// `.worktrees-backup` does not match.
String? worktreeCheckoutRoot(String path) {
  final segments = p.split(p.normalize(p.absolute(path)));
  // `.worktrees` must not be the first segment and needs a slug after it.
  for (var idx = segments.length - 2; idx >= 1; idx--) {
    if (segments[idx] == worktreesDirName) {
      return p.joinAll(segments.sublist(0, idx + 2));
    }
  }
  return null;
}

/// Returns an error message when [workingDir] is a pub project inside a
/// worktree checkout that has no `.dart_tool/package_config.json` of its
/// own, or null when it is safe to run package-resolving commands.
///
/// Worktrees live inside the repository (`<root>/.worktrees/<slug>`), and
/// Dart looks for the package config by walking up the directory tree. In a
/// fresh worktree that walk leaves the checkout and finds the main
/// checkout's config, so local `package:` imports silently resolve to the
/// main checkout's sources instead of the worktree's.
///
/// The walk here goes from [workingDir] up to and including the checkout
/// root. A package config at any level satisfies the check (this covers pub
/// workspaces, where only the workspace root has one, and projects that are
/// a sub-folder of the repository). A directory chain with no `pubspec.yaml`
/// is not a pub project and is left alone, since `pub get` could not fix it.
String? missingWorktreePackageConfig(Directory workingDir) {
  final start = p.normalize(p.absolute(workingDir.path));
  final checkoutRoot = worktreeCheckoutRoot(start);
  if (checkoutRoot == null) return null;

  var hasPubspec = false;
  var current = start;
  while (true) {
    final config = File(p.join(current, '.dart_tool', 'package_config.json'));
    if (config.existsSync()) return null;
    if (File(p.join(current, 'pubspec.yaml')).existsSync()) hasPubspec = true;
    if (p.equals(current, checkoutRoot)) break;
    current = p.dirname(current);
  }
  if (!hasPubspec) return null;

  return 'This project is in a git worktree ($checkoutRoot) that has no '
      '.dart_tool/package_config.json of its own. Dart would fall back to '
      "the main checkout's package config and resolve local package: "
      "imports to the main checkout's sources instead of this worktree's. "
      'Run the pub-get operation first (same project_dir and working_dir), '
      'then retry. If relative path dependencies point outside the '
      'repository, run pub-overrides before pub-get.';
}
