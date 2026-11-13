import 'dart:io';

import 'package:jhsware_code_git/git_mcp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Unit tests for the worktree helpers in worktree_support.dart.
void main() {
  group('slugifyBranch', () {
    test('matches builder_server for a slash branch', () {
      expect(slugifyBranch('orchestration/foo-123'), 'orchestration-foo-123');
    });

    test('collapses runs of invalid characters and trims dashes', () {
      expect(slugifyBranch('//feat//a b~c^d/'), 'feat-a-b-c-d');
      expect(slugifyBranch('--x--'), 'x');
      expect(slugifyBranch('v1.2_rc'), 'v1.2_rc');
    });

    test('worktreePathFor uses the slug under .worktrees', () {
      expect(
        worktreePathFor('/repo', 'orchestration/foo-123'),
        p.join('/repo', '.worktrees', 'orchestration-foo-123'),
      );
    });
  });

  group('parseWorktreePorcelain', () {
    const fixture = '''
worktree /repo
HEAD 1111111111111111111111111111111111111111
branch refs/heads/main

worktree /repo/.worktrees/feat-x
HEAD 2222222222222222222222222222222222222222
branch refs/heads/feat/x

worktree /repo/.worktrees/det
HEAD 3333333333333333333333333333333333333333
detached

worktree /repo/.worktrees/held
HEAD 4444444444444444444444444444444444444444
branch refs/heads/held
locked some reason

worktree /repo/.worktrees/gone
HEAD 5555555555555555555555555555555555555555
detached
prunable gitdir file points to non-existent location
''';

    test('parses main, branch, detached, locked and prunable entries', () {
      final entries = parseWorktreePorcelain(fixture);
      expect(entries, hasLength(5));

      expect(entries[0].path, '/repo');
      expect(entries[0].isMain, isTrue);
      expect(entries[0].branch, 'main');
      expect(entries[0].shortHead, '1111111');

      expect(entries[1].isMain, isFalse);
      expect(entries[1].branch, 'feat/x');
      expect(entries[1].detached, isFalse);

      expect(entries[2].branch, isNull);
      expect(entries[2].detached, isTrue);

      expect(entries[3].locked, isTrue);
      expect(entries[3].prunable, isFalse);

      expect(entries[4].prunable, isTrue);
      expect(entries[4].detached, isTrue);
    });

    test('returns an empty list for empty output', () {
      expect(parseWorktreePorcelain(''), isEmpty);
    });
  });

  test('isTransientLockError matches lock contention only', () {
    expect(isTransientLockError("fatal: Unable to create '/r/.git/x'"), isTrue);
    expect(isTransientLockError('error: could not lock config.lock'), isTrue);
    expect(isTransientLockError("'/r/.git/index.lock': File exists"), isTrue);
    expect(isTransientLockError("fatal: 'main' is already used"), isFalse);
  });

  group('with a repository', () {
    late Directory tempDir;
    late String repo;

    Future<String> git(List<String> args, {String? cwd}) async {
      final result = await Process.run(
        'git',
        args,
        workingDirectory: cwd ?? repo,
      );
      expect(result.exitCode, 0, reason: 'git $args: ${result.stderr}');
      return (result.stdout as String).trim();
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('git_wt_support_');
      repo = p.join(tempDir.path, 'repo');
      await Directory(repo).create();
      await git(['init', '--initial-branch=main']);
      await git(['config', 'user.email', 'test@example.com']);
      await git(['config', 'user.name', 'Test User']);
      await File(p.join(repo, 'a.txt')).writeAsString('a\n');
      await git(['add', 'a.txt']);
      await git(['commit', '--no-gpg-sign', '-m', 'init']);
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test('mainWorktreeRoot keeps the caller spelling', () async {
      final wt = p.join(repo, '.worktrees', 'x');
      await git(['worktree', 'add', '-b', 'x', wt]);

      expect(mainWorktreeRoot(repo), repo);
      expect(mainWorktreeRoot(wt), repo);
      expect(mainWorktreeRoot(tempDir.path), isNull);
    });

    test(
      'resolveMainWorktreeRoot falls back to git for other layouts',
      () async {
        final elsewhere = p.join(tempDir.path, 'elsewhere');
        await git(['worktree', 'add', '-b', 'y', elsewhere]);

        expect(mainWorktreeRoot(elsewhere), isNull);
        final root = await resolveMainWorktreeRoot(elsewhere);
        expect(canonicalPath(root), canonicalPath(repo));
      },
    );

    test('findWorktree matches through a symlinked spelling', () async {
      final link = p.join(tempDir.path, 'link');
      await Link(link).create(repo);

      final entries = await listWorktrees(Directory(repo));
      expect(findWorktree(entries, link)?.isMain, isTrue);
      expect(findWorktree(entries, p.join(tempDir.path, 'nope')), isNull);
    });

    test('addExcludeEntry appends a line only once', () async {
      final exclude = File(p.join(repo, '.git', 'info', 'exclude'));
      await exclude.writeAsString('# comment'); // no trailing newline

      await addExcludeEntry(Directory(repo), '.worktrees/');
      await addExcludeEntry(Directory(repo), '.worktrees/');

      final lines = await exclude.readAsLines();
      expect(lines.where((l) => l == '.worktrees/'), hasLength(1));
      expect(lines.first, '# comment');
    });

    test('hasMergeOrRebaseInProgress detects MERGE_HEAD', () async {
      expect(await hasMergeOrRebaseInProgress(repo), isFalse);
      final head = await git(['rev-parse', 'HEAD']);
      await File(p.join(repo, '.git', 'MERGE_HEAD')).writeAsString('$head\n');
      expect(await hasMergeOrRebaseInProgress(repo), isTrue);
    });

    test('isWorktreeDirty reports untracked files', () async {
      expect(await isWorktreeDirty(repo), isFalse);
      await File(p.join(repo, 'new.txt')).writeAsString('x');
      expect(await isWorktreeDirty(repo), isTrue);
    });
  });

  group('ensureProjectConfigParity', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('git_wt_parity_');
    });

    tearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });

    test('a config only in the worktree is accepted', () async {
      final original = await Directory(p.join(tempDir.path, 'o')).create();
      final worktree = await Directory(p.join(tempDir.path, 'w')).create();
      await File(p.join(worktree.path, 'jhsware_code.yaml')).writeAsString('x');

      await ensureProjectConfigParity(
        originalProjectDir: original.path,
        worktreeProjectDir: worktree.path,
      );
    });

    test('a differing config throws WorktreeParityError', () async {
      final original = await Directory(p.join(tempDir.path, 'o')).create();
      final worktree = await Directory(p.join(tempDir.path, 'w')).create();
      await File(p.join(original.path, 'jhsware-code.yaml')).writeAsString('a');
      await File(p.join(worktree.path, 'jhsware-code.yaml')).writeAsString('b');

      expect(
        () => ensureProjectConfigParity(
          originalProjectDir: original.path,
          worktreeProjectDir: worktree.path,
        ),
        throwsA(isA<WorktreeParityError>()),
      );
    });
  });
}
