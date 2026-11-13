import 'dart:convert';
import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:path/path.dart' as p;

import 'git_runner.dart';

// Helpers for git worktrees provisioned at `<repoRoot>/.worktrees/<slug>`.
// The layout, slug and exclude conventions match builder_server's
// `WorktreeManager`, so both tools agree on worktree paths.

/// Slug for a branch name, used as the worktree directory name.
///
/// `orchestration/foo-123` becomes `orchestration-foo-123`.
///
/// Must stay in sync with `WorktreeManager.slugifyBranch` in builder_server,
/// which provisions worktrees at `<repoRoot>/.worktrees/<branch-slug>`.
String slugifyBranch(String branch) => branch
    .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-')
    .replaceAll(RegExp(r'^-+|-+$'), '');

/// The main worktree root for [gitRoot], when it can be found without git.
///
/// - `<gitRoot>/.git` is a directory: [gitRoot] is the main worktree.
/// - [gitRoot] is a provisioned worktree (`<root>/.worktrees/<slug>`) and
///   `<root>/.git` is a directory: `<root>`.
///
/// The caller's path spelling is kept (no symlink resolution), so on macOS a
/// `/var/...` path is not turned into `/private/var/...`. Returns null when
/// neither applies; use [resolveMainWorktreeRoot] for the git fallback.
String? mainWorktreeRoot(String gitRoot) {
  final root = p.normalize(p.absolute(gitRoot));
  if (_isDirectory(p.join(root, '.git'))) return root;

  final parent = p.dirname(root);
  if (p.basename(parent) == worktreesDirName) {
    final candidate = p.dirname(parent);
    if (_isDirectory(p.join(candidate, '.git'))) return candidate;
  }
  // stripWorktreeInfix covers project paths below a checkout root.
  final stripped = stripWorktreeInfix(root);
  if (stripped != null && _isDirectory(p.join(stripped, '.git'))) {
    return stripped;
  }
  return null;
}

/// Like [mainWorktreeRoot], with a fallback to the first entry of
/// `git worktree list --porcelain` (git prints resolved paths there).
Future<String> resolveMainWorktreeRoot(String gitRoot) async {
  final known = mainWorktreeRoot(gitRoot);
  if (known != null) return known;
  final entries = await listWorktrees(Directory(gitRoot));
  if (entries.isEmpty) {
    throw StateError('Could not determine the main worktree of $gitRoot');
  }
  return entries.first.path;
}

/// Path of the worktree for [branch]: `<mainRoot>/.worktrees/<slug>`.
String worktreePathFor(String mainRoot, String branch) =>
    p.join(mainRoot, worktreesDirName, slugifyBranch(branch));

/// One entry of `git worktree list --porcelain`.
class WorktreeEntry {
  final String path;

  /// Full HEAD commit hash, or null when git printed none (bare repo).
  final String? head;

  /// Branch name without `refs/heads/`, or null when detached/bare.
  final String? branch;
  final bool detached;
  final bool locked;
  final bool prunable;

  /// True for the first entry, which git always reports as the main worktree.
  final bool isMain;

  const WorktreeEntry({
    required this.path,
    this.head,
    this.branch,
    this.detached = false,
    this.locked = false,
    this.prunable = false,
    this.isMain = false,
  });

  /// The first 7 characters of [head], or `-` when unknown.
  String get shortHead {
    final h = head;
    if (h == null || h.isEmpty) return '-';
    return h.length > 7 ? h.substring(0, 7) : h;
  }
}

/// Parse the output of `git worktree list --porcelain`.
///
/// Entries are separated by blank lines. The first entry is the main
/// worktree. `branch` has `refs/heads/` stripped.
List<WorktreeEntry> parseWorktreePorcelain(String stdout) {
  final entries = <WorktreeEntry>[];
  var block = <String>[];

  void flush() {
    if (block.isEmpty) return;
    final entry = _parseBlock(block, isMain: entries.isEmpty);
    if (entry != null) entries.add(entry);
    block = <String>[];
  }

  for (final line in const LineSplitter().convert(stdout)) {
    if (line.trim().isEmpty) {
      flush();
    } else {
      block.add(line);
    }
  }
  flush();
  return entries;
}

WorktreeEntry? _parseBlock(List<String> lines, {required bool isMain}) {
  String? path;
  String? head;
  String? branch;
  var detached = false;
  var locked = false;
  var prunable = false;

  for (final line in lines) {
    final space = line.indexOf(' ');
    final key = space < 0 ? line : line.substring(0, space);
    final value = space < 0 ? '' : line.substring(space + 1);
    switch (key) {
      case 'worktree':
        path = value;
      case 'HEAD':
        head = value;
      case 'branch':
        branch = value.startsWith('refs/heads/')
            ? value.substring('refs/heads/'.length)
            : value;
      case 'detached':
        detached = true;
      case 'locked':
        locked = true;
      case 'prunable':
        prunable = true;
    }
  }
  if (path == null) return null;
  return WorktreeEntry(
    path: path,
    head: head,
    branch: branch,
    detached: detached,
    locked: locked,
    prunable: prunable,
    isMain: isMain,
  );
}

/// List all worktrees of the repository that [anyCheckout] belongs to.
Future<List<WorktreeEntry>> listWorktrees(Directory anyCheckout) async {
  final result = await runGit(anyCheckout, ['worktree', 'list', '--porcelain']);
  if (result.exitCode != 0) {
    throw StateError('git worktree list failed: ${result.stderr}');
  }
  return parseWorktreePorcelain(result.stdout as String);
}

/// The entry in [entries] for [path], comparing resolved paths so that
/// `/var/...` and `/private/var/...` (macOS) match.
WorktreeEntry? findWorktree(List<WorktreeEntry> entries, String path) {
  final wanted = canonicalPath(path);
  for (final entry in entries) {
    if (p.equals(canonicalPath(entry.path), wanted)) return entry;
  }
  return null;
}

/// [path] with symlinks resolved, otherwise normalized.
///
/// For a path that does not exist (e.g. a worktree whose directory was
/// deleted), the deepest existing ancestor is resolved and the missing
/// segments are appended, so it still matches git's resolved spelling.
String canonicalPath(String path) {
  final normalized = p.normalize(p.absolute(path));
  var existing = normalized;
  final missing = <String>[];
  try {
    while (FileSystemEntity.typeSync(existing) ==
        FileSystemEntityType.notFound) {
      final parent = p.dirname(existing);
      if (parent == existing) return normalized;
      missing.insert(0, p.basename(existing));
      existing = parent;
    }
    final resolved =
        FileSystemEntity.typeSync(existing) == FileSystemEntityType.directory
        ? Directory(existing).resolveSymbolicLinksSync()
        : File(existing).resolveSymbolicLinksSync();
    return missing.isEmpty ? resolved : p.joinAll([resolved, ...missing]);
  } on FileSystemException {
    return normalized;
  }
}

/// Whether `git status --porcelain` in [path] reports anything.
Future<bool> isWorktreeDirty(String path) async {
  final result = await runGit(Directory(path), ['status', '--porcelain']);
  if (result.exitCode != 0) {
    throw StateError('git status failed in $path: ${result.stderr}');
  }
  return (result.stdout as String).trim().isNotEmpty;
}

/// Whether a merge or rebase is in progress in the worktree at [path].
Future<bool> hasMergeOrRebaseInProgress(String path) async {
  const markers = ['MERGE_HEAD', 'rebase-merge', 'rebase-apply'];
  final result = await runGit(Directory(path), [
    'rev-parse',
    for (final marker in markers) ...['--git-path', marker],
  ]);
  if (result.exitCode != 0) {
    throw StateError('git rev-parse failed in $path: ${result.stderr}');
  }
  for (final line in const LineSplitter().convert(result.stdout as String)) {
    final gitPath = line.trim();
    if (gitPath.isEmpty) continue;
    final abs = p.isAbsolute(gitPath) ? gitPath : p.join(path, gitPath);
    if (FileSystemEntity.typeSync(abs) != FileSystemEntityType.notFound) {
      return true;
    }
  }
  return false;
}

/// Add [entry] as a line of `<git-common-dir>/info/exclude`, unless that
/// exact line is already there. The exclude file is shared by all
/// worktrees of the repository and is never tracked.
Future<void> addExcludeEntry(Directory checkout, String entry) async {
  final result = await runGit(checkout, [
    'rev-parse',
    '--path-format=absolute',
    '--git-common-dir',
  ]);
  if (result.exitCode != 0) {
    throw StateError('Could not find the git common dir: ${result.stderr}');
  }
  final commonDir = (result.stdout as String).trim();
  final infoDir = Directory(p.join(commonDir, 'info'));
  await infoDir.create(recursive: true);
  final exclude = File(p.join(infoDir.path, 'exclude'));

  final existing = await exclude.exists() ? await exclude.readAsString() : '';
  if (const LineSplitter().convert(existing).contains(entry)) return;

  final separator = existing.isEmpty || existing.endsWith('\n') ? '' : '\n';
  await exclude.writeAsString(
    '$separator$entry\n',
    mode: FileMode.append,
    flush: true,
  );
}

/// Thrown when the project config in a worktree cannot be made identical
/// to the original project's config.
class WorktreeParityError implements Exception {
  final String message;
  const WorktreeParityError(this.message);

  @override
  String toString() => 'WorktreeParityError: $message';
}

/// Make the project config in [worktreeProjectDir] identical to the one in
/// [originalProjectDir], failing closed.
///
/// For each name in [configFileNames] that exists in the original: when the
/// worktree has no such file, it is copied and excluded from git. Then the
/// bytes are compared, and a [WorktreeParityError] is thrown on a mismatch
/// or on any error while copying. A config that exists only in the worktree
/// is fine: restrictions cannot be loosened that way.
Future<void> ensureProjectConfigParity({
  required String originalProjectDir,
  required String worktreeProjectDir,
}) async {
  for (final name in configFileNames) {
    final original = File(p.join(originalProjectDir, name));
    if (!await original.exists()) continue;
    final copy = File(p.join(worktreeProjectDir, name));

    try {
      if (!await copy.exists()) {
        await Directory(worktreeProjectDir).create(recursive: true);
        await addExcludeEntry(
          Directory(worktreeProjectDir),
          await _anchoredPattern(worktreeProjectDir, name),
        );
        await original.copy(copy.path);
      }
      final expected = await original.readAsBytes();
      final actual = await copy.readAsBytes();
      if (!_sameBytes(expected, actual)) {
        throw WorktreeParityError(
          '$name in the worktree (${copy.path}) differs from the original '
          '(${original.path}). The worktree would run with different tool '
          'permissions.',
        );
      }
    } on WorktreeParityError {
      rethrow;
    } catch (e) {
      throw WorktreeParityError('Could not copy $name to the worktree: $e');
    }
  }
}

/// Symlink `<original>/.fvm` (Flutter SDK pin) into the worktree project
/// dir, and exclude the link from git. Does nothing when the original has
/// no `.fvm` or the worktree already has one.
Future<bool> linkFvm({
  required String originalProjectDir,
  required String worktreeProjectDir,
}) async {
  final source = p.join(originalProjectDir, '.fvm');
  final link = p.join(worktreeProjectDir, '.fvm');
  if (FileSystemEntity.typeSync(source) == FileSystemEntityType.notFound) {
    return false;
  }
  if (FileSystemEntity.typeSync(link, followLinks: false) !=
      FileSystemEntityType.notFound) {
    return false;
  }
  await Directory(worktreeProjectDir).create(recursive: true);
  await addExcludeEntry(
    Directory(worktreeProjectDir),
    await _anchoredPattern(worktreeProjectDir, '.fvm'),
  );
  await Link(link).create(source);
  return true;
}

/// Whether git's [stderr] shows lock contention that is worth a retry.
bool isTransientLockError(String stderr) =>
    stderr.contains('index.lock') ||
    stderr.contains('config.lock') ||
    stderr.contains(".lock': File exists") ||
    stderr.contains('Unable to create');

/// Exclude pattern for [name] in [dir], anchored at the checkout root
/// (e.g. `/pkg/jhsware-code.yaml`) so it matches only that file.
Future<String> _anchoredPattern(String dir, String name) async {
  final result = await runGit(Directory(dir), ['rev-parse', '--show-prefix']);
  if (result.exitCode != 0) {
    throw StateError('git rev-parse --show-prefix failed: ${result.stderr}');
  }
  final prefix = (result.stdout as String).trim();
  return '/$prefix$name';
}

bool _isDirectory(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) ==
    FileSystemEntityType.directory;

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
