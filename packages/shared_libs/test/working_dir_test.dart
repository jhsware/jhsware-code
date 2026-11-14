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
  group('resolveWorkingDir', () {
    late Directory tempDir;
    late Directory projectDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('resolveWorkingDir_');
      projectDir = Directory('${tempDir.path}/project')..createSync();
      // Create sub-package structure
      Directory(
        '${projectDir.path}/packages/foo/lib',
      ).createSync(recursive: true);
      // Create a regular file for the "not a directory" test
      File('${projectDir.path}/some.txt').createSync();
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    test('null working_dir returns projectDir', () {
      final result = resolveWorkingDir(projectDir, null);
      expect(result.error, isNull);
      expect(result.directory!.path, projectDir.path);
    });

    test('empty string returns projectDir', () {
      final result = resolveWorkingDir(projectDir, '');
      expect(result.error, isNull);
      expect(result.directory!.path, projectDir.path);
    });

    test('whitespace-only returns projectDir', () {
      final result = resolveWorkingDir(projectDir, '   ');
      expect(result.error, isNull);
      expect(result.directory!.path, projectDir.path);
    });

    test('valid sub-package path resolves correctly', () {
      final result = resolveWorkingDir(projectDir, 'packages/foo');
      expect(result.error, isNull);
      expect(result.directory!.path, endsWith('packages/foo'));
    });

    test('nested valid path resolves correctly', () {
      final result = resolveWorkingDir(projectDir, 'packages/foo/lib');
      expect(result.error, isNull);
      expect(result.directory!.path, endsWith('packages/foo/lib'));
    });

    test('absolute path is rejected', () {
      final result = resolveWorkingDir(projectDir, '/etc/passwd');
      expect(result.directory, isNull);
      expect(result.error, contains('absolute'));
    });

    test('parent traversal (..) is rejected', () {
      final result = resolveWorkingDir(projectDir, '../escape');
      expect(result.directory, isNull);
      expect(result.error, isNotNull);
    });

    test('hidden segment is rejected', () {
      final result = resolveWorkingDir(projectDir, '.hidden/foo');
      expect(result.directory, isNull);
      expect(result.error, contains('hidden'));
    });

    test('non-existent path returns error', () {
      final result = resolveWorkingDir(projectDir, 'packages/does_not_exist');
      expect(result.directory, isNull);
      expect(result.error, contains('does not exist'));
    });

    test('file (not directory) returns error', () {
      final result = resolveWorkingDir(projectDir, 'some.txt');
      expect(result.directory, isNull);
      expect(result.error, contains('not a directory'));
    });

    test('sneaky escape via .. is caught by validation before filesystem', () {
      final result = resolveWorkingDir(projectDir, 'packages/foo/../../..');
      expect(result.directory, isNull);
      expect(result.error, isNotNull);
    });
  });

  group('resolveWorkingDir in git worktrees', () {
    late Directory tempDir;
    late String repo;
    late String worktree;

    ({Directory? directory, String? error}) resolve(
      String workingDir, {
      String? projectDir,
    }) => resolveWorkingDir(Directory(projectDir ?? repo), workingDir);

    void expectResolves(
      String workingDir,
      String expected, {
      String? projectDir,
    }) {
      final result = resolve(workingDir, projectDir: projectDir);
      expect(result.error, isNull, reason: workingDir);
      expect(result.directory!.path, expected, reason: workingDir);
    }

    void expectRefused(String workingDir, String text, {String? projectDir}) {
      final result = resolve(workingDir, projectDir: projectDir);
      expect(result.directory, isNull, reason: workingDir);
      expect(result.error, contains(text), reason: workingDir);
    }

    setUpAll(() async {
      tempDir = await Directory.systemTemp.createTemp('working_dir_wt_test_');
      repo = p.join(tempDir.path, 'repo');
      // Git tracks only directories that hold files, so each directory
      // needs a file to exist in the worktree.
      for (final file in [
        'lib/a.dart',
        'pkg/lib/a.dart',
        'packages/foo/a.dart',
      ]) {
        File(p.join(repo, file))
          ..createSync(recursive: true)
          ..writeAsStringSync('// $file\n');
      }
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

      // Untracked: exists only in the main checkout.
      await Directory(p.join(repo, 'pkg2', 'lib')).create(recursive: true);
    });

    tearDownAll(() async {
      await tempDir.delete(recursive: true);
    });

    test('plain paths are unchanged in a git repository', () {
      expectResolves('lib', p.join(repo, 'lib'));
      expectResolves('packages/foo', p.join(repo, 'packages', 'foo'));
    });

    test('the worktree root maps to the worktree checkout', () {
      expectResolves('.worktrees/feat-x', worktree);
      expectResolves('.worktrees/feat-x/', worktree);
    });

    test('a sub-dir maps to the same sub-dir in the worktree', () {
      expectResolves(
        '.worktrees/feat-x/packages/foo',
        p.join(worktree, 'packages', 'foo'),
      );
    });

    test('a sub-folder project maps to its folder in the worktree', () {
      final pkg = p.join(repo, 'pkg');
      expectResolves(
        '.worktrees/feat-x',
        p.join(worktree, 'pkg'),
        projectDir: pkg,
      );
      expectResolves(
        '.worktrees/feat-x/lib',
        p.join(worktree, 'pkg', 'lib'),
        projectDir: pkg,
      );
    });

    test('a sub-folder project missing in the worktree is refused', () {
      expectRefused(
        '.worktrees/feat-x',
        'does not exist',
        projectDir: p.join(repo, 'pkg2'),
      );
    });

    test('bare .worktrees points to worktree-list', () {
      expectRefused('.worktrees', 'worktree-list');
    });

    test('a missing worktree points to worktree-create, nothing created', () {
      expectRefused('.worktrees/missing', 'worktree-create');
      expect(
        Directory(p.join(repo, '.worktrees', 'missing')).existsSync(),
        isFalse,
      );
    });

    test('slugs that are not git worktrees are refused', () {
      expectRefused('.worktrees/fake', 'not a git worktree');
      expectRefused('.worktrees/file', 'not a git worktree');
      expectRefused('.worktrees/link', 'outside');
      expectRefused('.worktrees/bad name', 'Invalid worktree name');
    });

    test('hidden segments and .. after the slug are refused', () {
      expectRefused('.worktrees/feat-x/.git', 'hidden');
      expectRefused('.worktrees/feat-x/lib/../..', 'working_dir: ');
    });

    test('a missing path or a file in the worktree is refused', () {
      expectRefused('.worktrees/feat-x/does_not_exist', 'does not exist');
      expectRefused('.worktrees/feat-x/lib/a.dart', 'not a directory');
    });

    test('a project registered on the worktree uses plain paths only', () {
      expectRefused('.worktrees/feat-x', 'not available', projectDir: worktree);
      expectResolves('lib', p.join(worktree, 'lib'), projectDir: worktree);
    });

    test('path-rule errors start with "working_dir:", others keep text', () {
      for (final wd in [
        '.worktrees',
        '.worktrees/missing',
        '.worktrees/fake',
        '.worktrees/feat-x/.git',
      ]) {
        expect(resolve(wd).error, startsWith('working_dir: '), reason: wd);
      }
      expect(
        resolve('.worktrees/feat-x/nope').error,
        'working_dir does not exist: .worktrees/feat-x/nope',
      );
      expect(
        resolve('.worktrees/feat-x/lib/a.dart').error,
        'working_dir is not a directory: .worktrees/feat-x/lib/a.dart',
      );
    });
  });

  group('worktreeProjectDirMismatch', () {
    String? mismatch(String requested, String resolved, {String? workingDir}) =>
        worktreeProjectDirMismatch(
          requested: requested,
          resolvedProjectDir: resolved,
          workingDir: workingDir,
        );

    test(
      'worktree root aliased to the repo root names the equivalent call',
      () {
        final message = mismatch('/r/.worktrees/feat-x', '/r');
        expect(message, contains('project_dir="/r"'));
        expect(message, contains('working_dir=".worktrees/feat-x"'));
        expect(message, contains('git worktree "feat-x"'));
        expect(message, contains("main checkout's files"));
      },
    );

    test('a sub-folder project maps to the worktree root', () {
      expect(
        mismatch('/r/.worktrees/feat-x/pkg', '/r/pkg'),
        contains('working_dir=".worktrees/feat-x"'),
      );
    });

    test('a folder inside the project becomes the sub-dir', () {
      expect(
        mismatch('/r/.worktrees/feat-x/packages/foo', '/r'),
        contains('working_dir=".worktrees/feat-x/packages/foo"'),
      );
    });

    test('a plain working_dir is appended', () {
      expect(
        mismatch('/r/.worktrees/feat-x', '/r', workingDir: 'lib'),
        contains('working_dir=".worktrees/feat-x/lib"'),
      );
      expect(
        mismatch('/r/.worktrees/feat-x/packages/foo', '/r', workingDir: 'lib'),
        contains('working_dir=".worktrees/feat-x/packages/foo/lib"'),
      );
    });

    test('a .worktrees, unsafe or blank working_dir is not appended', () {
      for (final wd in ['.worktrees/feat-x', '../x', '/abs', '  ']) {
        expect(
          mismatch('/r/.worktrees/feat-x', '/r', workingDir: wd),
          contains('working_dir=".worktrees/feat-x"'),
          reason: wd,
        );
      }
    });

    test('a repository-side request is not a mismatch', () {
      expect(mismatch('/r', '/r'), isNull);
      expect(mismatch('/r/pkg', '/r'), isNull);
    });

    test('a server registered on the worktree is not a mismatch', () {
      expect(mismatch('/r/.worktrees/feat-x', '/r/.worktrees/feat-x'), isNull);
      expect(
        mismatch('/r/.worktrees/feat-x/pkg', '/r/.worktrees/feat-x'),
        isNull,
      );
      expect(mismatch('/r', '/r/.worktrees/feat-x'), isNull);
    });
  });
}
