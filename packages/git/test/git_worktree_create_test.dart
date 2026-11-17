import 'dart:io';

import 'package:jhsware_code_git/git_mcp.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Tests for the worktree-create and worktree-list operations.
///
/// Each test uses a real temporary repository with an initial commit on
/// `main`. Worktrees are created at `<repo>/.worktrees/<branch-slug>`.
void main() {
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

  Future<String> commitFile(String rel, String content, {String? cwd}) async {
    final dir = cwd ?? repo;
    final file = File(p.join(dir, rel));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    await git(['add', rel], cwd: dir);
    await git(['commit', '--no-gpg-sign', '-m', 'add $rel'], cwd: dir);
    return git(['rev-parse', 'HEAD'], cwd: dir);
  }

  WorktreeOperations opsFor(String checkout, {String? project}) =>
      WorktreeOperations(
        workingDir: Directory(checkout),
        projectDir: Directory(project ?? checkout),
        allowedPaths: [project ?? checkout],
      );

  Future<String> create(
    String branch, {
    String? from,
    String? checkout,
    String? project,
  }) async {
    final result = await opsFor(
      checkout ?? repo,
      project: project,
    ).worktreeCreate(branch, from);
    return (result.content.first as TextContent).text;
  }

  String wtPath(String slug) => p.join(repo, '.worktrees', slug);

  Future<String> porcelain() => git(['worktree', 'list', '--porcelain']);

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('git_wt_create_');
    repo = p.join(tempDir.path, 'repo');
    await Directory(repo).create();
    await git(['init', '--initial-branch=main']);
    await git(['config', 'user.email', 'test@example.com']);
    await git(['config', 'user.name', 'Test User']);
    await commitFile('a.txt', 'a\n');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('worktree-create', () {
    test('creates a new branch at .worktrees/<slug>', () async {
      final text = await create('orchestration/foo-123');
      final wt = wtPath('orchestration-foo-123');

      expect(
        text,
        contains('Created worktree for branch orchestration/foo-123'),
      );
      expect(text, contains('Path: $wt (.worktrees/orchestration-foo-123)'));
      expect(text, contains('Project path: $wt'));
      expect(text, contains('.worktrees/orchestration-foo-123/<path>'));
      expect(text, contains('worktree=orchestration/foo-123'));
      expect(
        await git(['rev-parse', '--abbrev-ref', 'HEAD'], cwd: wt),
        'orchestration/foo-123',
      );
      expect(await git(['status', '--porcelain']), isEmpty);
    });

    test('starts a new branch at "from"', () async {
      final first = await git(['rev-parse', 'HEAD']);
      await commitFile('b.txt', 'b\n');

      await create('old', from: first);
      expect(await git(['rev-parse', 'HEAD'], cwd: wtPath('old')), first);
    });

    test('checks out an existing branch', () async {
      await git(['branch', 'existing']);
      final text = await create('existing');

      expect(text, contains('Created worktree for branch existing'));
      expect(
        await git([
          'rev-parse',
          '--abbrev-ref',
          'HEAD',
        ], cwd: wtPath('existing')),
        'existing',
      );
    });

    test('refuses "from" for an existing branch', () async {
      await git(['branch', 'existing']);
      final text = await create('existing', from: 'HEAD');

      expect(text, startsWith('Error:'));
      expect(text, contains('"from" only applies to new branches'));
      expect(Directory(wtPath('existing')).existsSync(), isFalse);
    });

    test('reports a branch that is checked out elsewhere', () async {
      final text = await create('main');

      expect(text, startsWith('Error creating worktree for branch main'));
      expect(text, contains('already'));
      expect(Directory(wtPath('main')).existsSync(), isFalse);
    });

    test('returns the existing worktree on a second call', () async {
      await create('feat');
      final before = await porcelain();
      final text = await create('feat');

      expect(text, contains('Worktree already exists for branch feat'));
      expect(text, contains('Path: ${wtPath('feat')}'));
      expect(await porcelain(), before);
    });

    test('refuses a path that holds another branch', () async {
      await create('a/b');
      final text = await create('a-b');

      expect(text, startsWith('Error:'));
      expect(text, contains('holds branch a/b'));
      expect(Directory(wtPath('a-b')).existsSync(), isTrue);
      expect(await git(['branch', '--list', 'a-b']), isEmpty);
    });

    test('refuses a path that is not a registered worktree', () async {
      final stray = File(p.join(wtPath('stray'), 'keep.txt'));
      await stray.parent.create(recursive: true);
      await stray.writeAsString('keep');

      final text = await create('stray');
      expect(text, contains('not a registered git worktree'));
      expect(stray.existsSync(), isTrue);
    });

    test('rejects an invalid branch name before git worktree add', () async {
      final text = await create('bad..name');

      expect(text, startsWith('Error: Invalid branch name'));
      expect(Directory(p.join(repo, '.worktrees')).existsSync(), isFalse);
    });

    test('adds .worktrees/ to info/exclude exactly once', () async {
      await create('one');
      await create('two');

      final lines = await File(
        p.join(repo, '.git', 'info', 'exclude'),
      ).readAsLines();
      expect(lines.where((l) => l == '.worktrees/'), hasLength(1));
      expect(await git(['status', '--porcelain']), isEmpty);
    });

    test('from inside a worktree creates under the main root', () async {
      await create('outer');
      final outer = wtPath('outer');
      final outerHead = await commitFile('o.txt', 'o\n', cwd: outer);

      final text = await create('inner', checkout: outer);
      expect(text, contains('Path: ${wtPath('inner')}'));
      expect(Directory(wtPath('inner')).existsSync(), isTrue);
      expect(Directory(p.join(outer, '.worktrees')).existsSync(), isFalse);
      // The default start point is the HEAD of the calling checkout.
      expect(await git(['rev-parse', 'HEAD'], cwd: wtPath('inner')), outerHead);
    });
  });

  group('worktree-create environment parity', () {
    test('copies an untracked config byte for byte', () async {
      const config = 'allowed_paths:\n  git:\n    - lib\n';
      await File(p.join(repo, 'jhsware-code.yaml')).writeAsString(config);

      await create('cfg');
      final copy = File(p.join(wtPath('cfg'), 'jhsware-code.yaml'));
      expect(await copy.readAsString(), config);
      expect(await git(['status', '--porcelain'], cwd: wtPath('cfg')), isEmpty);
    });

    test('sub-folder project gets its config and project path', () async {
      await commitFile(p.join('pkg', 'readme.txt'), 'r\n');
      final pkg = p.join(repo, 'pkg');
      await File(p.join(pkg, 'jhsware_code.yaml')).writeAsString('x: 1\n');

      final text = await create('sub', project: pkg);
      final wtPkg = p.join(wtPath('sub'), 'pkg');
      expect(text, contains('Project path: $wtPkg'));
      expect(
        await File(p.join(wtPkg, 'jhsware_code.yaml')).readAsString(),
        'x: 1\n',
      );
      expect(await git(['status', '--porcelain'], cwd: wtPath('sub')), isEmpty);
    });

    test('a differing tracked config removes the new worktree', () async {
      await git(['checkout', '-b', 'tracked']);
      await commitFile('jhsware-code.yaml', 'tracked: true\n');
      await git(['checkout', 'main']);
      await File(p.join(repo, 'jhsware-code.yaml')).writeAsString('local\n');

      final text = await create('tracked');
      expect(text, startsWith('Error: project config parity failed'));
      expect(Directory(wtPath('tracked')).existsSync(), isFalse);
      expect(await porcelain(), isNot(contains('.worktrees/tracked')));
      // The existing branch is kept.
      expect(await git(['branch', '--list', 'tracked']), contains('tracked'));
    });

    test('a parity failure also deletes a branch it created', () async {
      await git(['checkout', '-b', 'tracked']);
      await commitFile('jhsware-code.yaml', 'tracked: true\n');
      await git(['checkout', 'main']);
      await File(p.join(repo, 'jhsware-code.yaml')).writeAsString('local\n');

      final text = await create('fresh', from: 'tracked');
      expect(text, startsWith('Error: project config parity failed'));
      expect(Directory(wtPath('fresh')).existsSync(), isFalse);
      expect(await git(['branch', '--list', 'fresh']), isEmpty);
    });

    test('symlinks .fvm from the original project', () async {
      final fvm = Directory(p.join(repo, '.fvm'));
      await fvm.create();
      await File(p.join(fvm.path, 'fvm_config.json')).writeAsString('{}');

      final text = await create('fvm');
      final link = p.join(wtPath('fvm'), '.fvm');
      expect(text, contains('Linked .fvm'));
      expect(FileSystemEntity.isLinkSync(link), isTrue);
      expect(Link(link).targetSync(), fvm.path);
      expect(await git(['status', '--porcelain'], cwd: wtPath('fvm')), isEmpty);
    });
  });

  group('worktree-list', () {
    Future<String> list() async {
      final result = await opsFor(repo).worktreeList();
      return (result.content.first as TextContent).text;
    }

    test('shows main and linked worktrees with flags', () async {
      await create('feat/x');
      final head = (await git(['rev-parse', 'HEAD'])).substring(0, 7);

      var lines = (await list()).split('\n');
      expect(lines, hasLength(2));
      expect(lines[0], endsWith('main  $head  [main]'));
      expect(lines[1], '.worktrees/feat-x  feat/x  $head');

      await File(p.join(wtPath('feat-x'), 'new.txt')).writeAsString('n');
      lines = (await list()).split('\n');
      expect(lines[1], '.worktrees/feat-x  feat/x  $head  [dirty]');
    });

    test('marks detached and locked worktrees', () async {
      await git(['worktree', 'add', '--detach', wtPath('det')]);
      await git(['worktree', 'lock', wtPath('det')]);

      final text = await list();
      expect(text, contains('.worktrees/det  detached'));
      expect(text, contains('[locked]'));
    });

    // A repository that was moved: git still lists the external worktree
    // (its directory exists, so it is not prunable), but the worktree's
    // `.git` file points at the old location and git fails inside it.
    test('flags a worktree of a moved repository as broken', () async {
      await git([
        'worktree',
        'add',
        '-b',
        'old-wt',
        p.join(tempDir.path, 'ext', 'old-wt'),
      ]);
      final moved = p.join(tempDir.path, 'moved');
      await Directory(repo).rename(moved);
      repo = moved;
      await create('feat/x');
      await File(p.join(wtPath('feat-x'), 'new.txt')).writeAsString('n');
      final head = (await git(['rev-parse', 'HEAD'])).substring(0, 7);

      expect(await porcelain(), isNot(contains('prunable')));

      final lines = (await list()).split('\n');
      expect(lines, hasLength(6));
      expect(lines[0], endsWith('main  $head  [main]'));
      expect(
        lines.sublist(1, 3),
        containsAll([
          endsWith('ext/old-wt  old-wt  $head  [broken]'),
          '.worktrees/feat-x  feat/x  $head  [dirty]',
        ]),
      );
      expect(lines[3], isEmpty);
      expect(lines[4], startsWith('Broken: git status failed in '));
      expect(lines[4], contains(p.join('ext', 'old-wt')));
      expect(lines[4], contains('not a git repository'));
      expect(lines[5], contains('"git worktree repair <path>"'));
      expect(lines[5], contains('"git worktree prune"'));
      expect(lines[5], endsWith('Nothing was changed.'));
    });

    test('flags a worktree with a dangling .git file as broken', () async {
      await create('bad');
      await File(
        p.join(wtPath('bad'), '.git'),
      ).writeAsString('gitdir: /nonexistent/repo/.git/worktrees/bad\n');
      final head = (await git(['rev-parse', 'HEAD'])).substring(0, 7);

      final lines = (await list()).split('\n');
      expect(lines, hasLength(5));
      expect(lines[0], endsWith('main  $head  [main]'));
      expect(lines[1], '.worktrees/bad  bad  $head  [broken]');
      expect(lines[2], isEmpty);
      expect(lines[3], startsWith('Broken: git status failed in '));
      expect(lines[3], contains('not a git repository'));
      expect(lines[4], contains('"git worktree repair <path>"'));

      // Listing changes nothing: the entry is still registered.
      expect(await porcelain(), contains(p.join('.worktrees', 'bad')));
    });
  });
}
