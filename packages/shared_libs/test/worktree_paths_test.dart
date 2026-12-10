import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

Future<void> _git(String dir, List<String> args) async {
  final result = await Process.run('git', [
    '-c',
    'user.name=Test',
    '-c',
    'user.email=test@example.com',
    '-c',
    'commit.gpgsign=false',
    ...args,
  ], workingDirectory: dir);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')} failed: ${result.stderr}');
  }
}

void main() {
  late Directory tempDir;
  late String repo;
  late String worktree;

  ResolvedToolPath read(String relPath, {String? projectDir}) =>
      resolveToolPath(
        projectDir: projectDir ?? repo,
        relPath: relPath,
        access: WorktreeAccess.read,
      );

  ResolvedToolPath write(String relPath, {String? projectDir}) =>
      resolveToolPath(
        projectDir: projectDir ?? repo,
        relPath: relPath,
        access: WorktreeAccess.write,
      );

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('worktree_paths_test_');
    repo = p.join(tempDir.path, 'repo');
    await Directory(p.join(repo, 'lib')).create(recursive: true);
    await Directory(p.join(repo, 'pkg', 'lib')).create(recursive: true);
    await File(p.join(repo, 'lib', 'a.dart')).writeAsString('main\n');
    await File(p.join(repo, 'pkg', 'lib', 'a.dart')).writeAsString('pkg\n');
    await _git(repo, ['init', '-q']);
    await _git(repo, ['add', '.']);
    await _git(repo, ['commit', '-q', '-m', 'init']);
    worktree = p.join(repo, '.worktrees', 'feat-x');
    await _git(repo, ['worktree', 'add', '-q', worktree, '-b', 'feat-x']);

    // Negative fixtures: a slug dir with a `.git` directory, a plain file,
    // and a symlink to a "worktree" outside `.worktrees`.
    await Directory(
      p.join(repo, '.worktrees', 'fake', '.git'),
    ).create(recursive: true);
    await File(p.join(repo, '.worktrees', 'file')).writeAsString('x');
    final outside = p.join(tempDir.path, 'outside');
    await Directory(outside).create();
    await File(p.join(outside, '.git')).writeAsString('gitdir: /nowhere\n');
    await Link(p.join(repo, '.worktrees', 'link')).create(outside);
  });

  tearDownAll(() async {
    await tempDir.delete(recursive: true);
  });

  group('normal paths', () {
    test('map to the project dir', () {
      final r = read('lib/a.dart');
      expect(r.error, isNull);
      expect(r.absolutePath, p.join(repo, 'lib', 'a.dart'));
      expect(r.permissionPath, r.absolutePath);
      expect(r.worktreeSlug, isNull);
      expect(r.isWorktreePath, isFalse);
      expect(r.displayPath(r.relativeToBase(r.absolutePath)), 'lib/a.dart');
    });

    test('. maps to the project dir', () {
      final r = read('.');
      expect(r.error, isNull);
      expect(r.absolutePath, repo);
    });

    test('keep the plain rules and the allowed-paths hint', () {
      final hidden = read('.git/config');
      expect(hidden.error, contains('No hidden'));
      expect(hidden.errorMessage('HINT'), endsWith('. HINT'));
      expect(read('lib/../x').error, isNotNull);
      expect(read('/.worktrees/feat-x/lib').error, contains('absolute'));
      expect(read('/.worktrees/feat-x/lib').isWorktreePath, isFalse);
    });
  });

  group('worktree paths from a repo-root project', () {
    test('map to the worktree and check the main checkout path', () {
      final r = read('.worktrees/feat-x/lib/a.dart');
      expect(r.error, isNull);
      expect(r.absolutePath, p.join(worktree, 'lib', 'a.dart'));
      expect(r.permissionPath, p.join(repo, 'lib', 'a.dart'));
      expect(r.worktreeSlug, 'feat-x');
      expect(r.isWorktreePath, isTrue);
      expect(
        r.displayPath(r.relativeToBase(r.absolutePath)),
        '.worktrees/feat-x/lib/a.dart',
      );
    });

    test('writes below the worktree root are allowed', () {
      final r = write('.worktrees/feat-x/lib/new/b.dart');
      expect(r.error, isNull);
      expect(r.absolutePath, p.join(worktree, 'lib', 'new', 'b.dart'));
      expect(r.permissionPath, p.join(repo, 'lib', 'new', 'b.dart'));
    });

    test('the worktree root is readable, not writable', () {
      final r = read('.worktrees/feat-x');
      expect(r.error, isNull);
      expect(r.absolutePath, worktree);
      expect(r.permissionPath, repo);
      expect(r.displayPath('.'), '.worktrees/feat-x');
      expect(read('.worktrees/feat-x/').error, isNull);

      expect(write('.worktrees/feat-x').error, contains('worktree-create'));
      expect(write('.worktrees/feat-x/').error, contains('worktree-create'));
    });

    test('bare .worktrees points to the git tool', () {
      expect(read('.worktrees').error, contains('worktree-list'));
      expect(read('.worktrees/').error, contains('worktree-list'));
      expect(write('.worktrees').error, contains('worktree-create'));
      // Worktree errors carry no allowed-paths hint.
      expect(read('.worktrees').errorMessage('HINT'), isNot(contains('HINT')));
    });

    test('a missing slug is refused for reads and writes', () {
      for (final r in [
        read('.worktrees/missing/lib/a.dart'),
        write('.worktrees/missing/lib/a.dart'),
      ]) {
        expect(r.error, contains('does not exist'));
        expect(r.error, contains('worktree-create'));
      }
      expect(write('.worktrees/missing').error, contains('worktree-create'));
    });

    test('invalid slugs are refused', () {
      expect(read('.worktrees/../lib').error, contains('Invalid worktree'));
      expect(read('.worktrees/./lib').error, contains('Invalid worktree'));
      expect(read('.worktrees/a b/lib').error, contains('Invalid worktree'));
    });

    test('slugs that are not git worktrees are refused', () {
      expect(read('.worktrees/fake/lib').error, contains('not a git worktree'));
      expect(read('.worktrees/file').error, contains('not a git worktree'));
    });

    test('a symlinked slug that escapes .worktrees is refused', () {
      expect(read('.worktrees/link/lib').error, contains('resolves outside'));
      expect(write('.worktrees/link/a.dart').error, contains('outside'));
    });

    test('hidden segments and .. in <rest> are refused', () {
      final hidden = read('.worktrees/feat-x/.git');
      expect(hidden.error, contains('No hidden'));
      expect(hidden.errorMessage('HINT'), endsWith('. HINT'));
      expect(read('.worktrees/feat-x/lib/.env').error, contains('No hidden'));
      // validateRelativePath reports `..` as a hidden segment.
      expect(write('.worktrees/feat-x/lib/../x').error, isNotNull);
    });
  });

  group('worktree paths from a sub-folder project', () {
    test('map below the project folder inside the worktree', () {
      final pkg = p.join(repo, 'pkg');
      final r = read('.worktrees/feat-x/lib/a.dart', projectDir: pkg);
      expect(r.error, isNull);
      expect(r.absolutePath, p.join(worktree, 'pkg', 'lib', 'a.dart'));
      expect(r.permissionPath, p.join(pkg, 'lib', 'a.dart'));
      expect(r.baseDir, p.join(worktree, 'pkg'));

      final root = read('.worktrees/feat-x', projectDir: pkg);
      expect(root.absolutePath, p.join(worktree, 'pkg'));
      expect(root.permissionPath, pkg);
    });
  });

  group('session registered on a worktree', () {
    test('refuses .worktrees paths and keeps normal paths', () {
      final r = read('.worktrees/feat-x/lib/a.dart', projectDir: worktree);
      expect(r.error, contains('not available'));

      final normal = read('lib/a.dart', projectDir: worktree);
      expect(normal.error, isNull);
      expect(normal.absolutePath, p.join(worktree, 'lib', 'a.dart'));
    });
  });

  group('project outside a git repository', () {
    test('refuses .worktrees paths', () async {
      final noGit = await Directory(p.join(tempDir.path, 'nogit')).create();
      final r = read('.worktrees/feat-x/lib', projectDir: noGit.path);
      expect(r.error, contains('git repository'));
      expect(read('lib', projectDir: noGit.path).error, isNull);
    });
  });

  group('remapAllowedPathIntoWorktree', () {
    String? remap(String allowed) => remapAllowedPathIntoWorktree(
      repoRoot: '/r',
      worktreeRoot: '/r/.worktrees/feat-x',
      allowed: allowed,
    );

    test('the repository root maps to the worktree root', () {
      expect(remap('/r'), '/r/.worktrees/feat-x');
    });

    test('a path in the repository maps to the same path in the '
        'worktree', () {
      expect(remap('/r/pkg/lib'), '/r/.worktrees/feat-x/pkg/lib');
      expect(remap('/r/pkg/../lib/'), '/r/.worktrees/feat-x/lib');
    });

    test('a path outside the repository is dropped', () {
      expect(remap('/other'), isNull);
      expect(remap('/r-sibling/lib'), isNull);
      expect(remap('/'), isNull);
    });
  });
}
