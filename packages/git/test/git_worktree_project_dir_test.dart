@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:jhsware_code_shared_libs/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// A worktree path as `project_dir`, end to end through the real server.
///
/// The server is registered on the main checkout, so a `project_dir` of
/// `<repo>/.worktrees/<slug>` is an alias of it (resolveProjectDirAlias).
/// Git must then run inside that worktree and leave the main checkout alone.
///
/// Each test gets a fresh repository at the same path: an initial commit on
/// `main`, a branch `other` with one more commit (`other.txt`), and a
/// worktree for `feat-x` at `.worktrees/feat-x` with one commit of its own
/// (`wt.txt`).
void main() {
  const prefix = '[worktree feat-x: .worktrees/feat-x]';

  late Directory tmp;
  late String repo;
  late String wt;
  late Process server;
  late McpStdioTestClient client;

  Future<String> git(List<String> args, {String? cwd}) async {
    final result = await Process.run(
      'git',
      args,
      workingDirectory: cwd ?? repo,
    );
    expect(result.exitCode, 0, reason: 'git $args: ${result.stderr}');
    return (result.stdout as String).trim();
  }

  Future<bool> gitSucceeds(List<String> args) async =>
      (await Process.run('git', args, workingDirectory: repo)).exitCode == 0;

  Future<void> writeFile(String root, String rel, String content) async {
    final file = File(p.join(root, rel));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<String> readFile(String root, String rel) =>
      File(p.join(root, rel)).readAsString();

  /// HEAD, branch, working tree status and index of the main checkout.
  Future<List<String>> mainState() async => [
    await git(['rev-parse', 'HEAD']),
    await git(['rev-parse', '--abbrev-ref', 'HEAD']),
    await git(['status', '--porcelain', '-uall']),
    await git(['diff', '--cached']),
  ];

  Future<(Process, McpStdioTestClient)> startServer(
    String projectDir, {
    bool readOnly = false,
  }) async {
    final process = await Process.start(Platform.resolvedExecutable, [
      'bin/git_mcp.dart',
      if (readOnly) '--read-only',
      '--project-dir=$projectDir',
    ]);
    final started = McpStdioTestClient(process);
    await started.initialize(clientName: 'git-worktree-project-dir-test');
    return (process, started);
  }

  Future<String> call(
    String projectDir,
    String operation, [
    Map<String, dynamic>? more,
    McpStdioTestClient? on,
  ]) => (on ?? client).callTool('git', {
    'project_dir': projectDir,
    'operation': operation,
    ...?more,
  });

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('git_wt_project_dir_');
    repo = p.join(tmp.path, 'repo');
    wt = p.join(repo, '.worktrees', 'feat-x');
    Directory(repo).createSync();
    (server, client) = await startServer(repo);
  });

  tearDownAll(() {
    server.kill();
    tmp.deleteSync(recursive: true);
  });

  setUp(() async {
    final dir = Directory(repo);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync();
    await git(['init', '-q', '--initial-branch=main']);
    await git(['config', 'user.email', 'test@example.com']);
    await git(['config', 'user.name', 'Test User']);
    await git(['config', 'commit.gpgsign', 'false']);
    await writeFile(repo, 'a.txt', 'a\n');
    await writeFile(repo, 'pkg/p.txt', 'p\n');
    await git(['add', '-A']);
    await git(['commit', '-q', '-m', 'Initial commit']);
    await File(
      p.join(repo, '.git', 'info', 'exclude'),
    ).writeAsString('/.worktrees/\n', mode: FileMode.append);

    await git(['checkout', '-q', '-b', 'other']);
    await writeFile(repo, 'other.txt', 'other\n');
    await git(['add', 'other.txt']);
    await git(['commit', '-q', '-m', 'other commit']);
    await git(['checkout', '-q', 'main']);

    await git(['worktree', 'add', '-q', '-b', 'feat-x', wt]);
    await writeFile(wt, 'wt.txt', 'wt\n');
    await git(['add', 'wt.txt'], cwd: wt);
    await git(['commit', '-q', '-m', 'feat commit'], cwd: wt);
  });

  group('project_dir is the worktree, server is on the main checkout', () {
    test('merge merges into the worktree branch, not into main', () async {
      final before = await mainState();

      final text = await call(wt, 'merge', {'branch': 'other'});

      expect(text, startsWith(prefix));
      expect(text, contains('Merged other into feat-x'));
      expect(await mainState(), before);
      expect(File(p.join(repo, 'other.txt')).existsSync(), isFalse);
      expect(await readFile(wt, 'other.txt'), 'other\n');
      expect(
        await gitSucceeds(['merge-base', '--is-ancestor', 'other', 'feat-x']),
        isTrue,
      );
      expect(
        await gitSucceeds(['merge-base', '--is-ancestor', 'other', 'main']),
        isFalse,
      );
    });

    test('add and commit land on the worktree branch', () async {
      final before = await mainState();
      await writeFile(wt, 'new.txt', 'new\n');

      final added = await call(wt, 'add', {
        'files': ['new.txt'],
      });
      final committed = await call(wt, 'commit', {
        'message': 'wt commit',
        'sign': 'none',
      });

      expect(added, startsWith(prefix));
      expect(added, contains('Staged files: new.txt'));
      expect(committed, startsWith(prefix));
      expect(await git(['log', '-1', '--format=%s', 'feat-x']), 'wt commit');
      expect(await git(['status', '--porcelain'], cwd: wt), isEmpty);
      expect(await mainState(), before);
    });

    test('status, diff and log report the worktree', () async {
      await writeFile(wt, 'a.txt', 'changed\n');

      final status = await call(wt, 'status');
      final diff = await call(wt, 'diff');
      final log = await call(wt, 'log');

      expect(status, startsWith(prefix));
      expect(status, contains('## feat-x'));
      expect(status, contains('a.txt'));
      expect(diff, startsWith(prefix));
      expect(diff, contains('+changed'));
      expect(log, startsWith(prefix));
      expect(log, contains('feat commit'));
    });

    test('unstage only changes the worktree index', () async {
      await writeFile(wt, 'new.txt', 'new\n');
      await git(['add', 'new.txt'], cwd: wt);
      final before = await mainState();

      final text = await call(wt, 'unstage', {
        'files': ['new.txt'],
      });

      expect(text, startsWith(prefix));
      expect(await git(['status', '--porcelain'], cwd: wt), '?? new.txt');
      expect(await mainState(), before);
    });

    test('stash and stash-pop keep the main checkout untouched', () async {
      await writeFile(repo, 'a.txt', 'main change\n');
      await writeFile(wt, 'a.txt', 'wt change\n');

      final stashed = await call(wt, 'stash', {'message': 'wt stash'});

      expect(stashed, startsWith(prefix));
      expect(await git(['status', '--porcelain'], cwd: wt), isEmpty);
      expect(await readFile(repo, 'a.txt'), 'main change\n');

      final popped = await call(wt, 'stash-pop');

      expect(popped, startsWith(prefix));
      expect(await readFile(wt, 'a.txt'), 'wt change\n');
      expect(await readFile(repo, 'a.txt'), 'main change\n');
    });

    test('tag-create tags the worktree HEAD', () async {
      final text = await call(wt, 'tag-create', {'tag': 't1'});

      expect(text, startsWith(prefix));
      final tagged = await git(['rev-parse', 't1']);
      expect(tagged, await git(['rev-parse', 'feat-x']));
      expect(tagged, isNot(await git(['rev-parse', 'main'])));
    });

    test('branch-switch and branch-create are refused', () async {
      final before = await mainState();

      final switched = await call(wt, 'branch-switch', {'branch': 'other'});
      final created = await call(wt, 'branch-create', {'branch': 'new'});

      for (final text in [switched, created]) {
        expect(text, startsWith('Error: '));
        expect(text, contains('worktree-create'));
      }
      expect(await mainState(), before);
      expect(
        await git(['rev-parse', '--abbrev-ref', 'HEAD'], cwd: wt),
        'feat-x',
      );
      expect(
        await gitSucceeds([
          'show-ref',
          '--verify',
          '--quiet',
          'refs/heads/new',
        ]),
        isFalse,
      );
    });

    test('worktree-remove refuses the worktree in project_dir', () async {
      final text = await call(wt, 'worktree-remove', {'branch': 'feat-x'});

      expect(text, contains('the worktree this session runs in'));
      expect(Directory(wt).existsSync(), isTrue);
    });

    test('worktree= must name the same worktree as project_dir', () async {
      await git(['worktree', 'add', '-q', '-b', 'feat-y', '.worktrees/feat-y']);

      final same = await call(wt, 'status', {'worktree': 'feat-x'});
      final other = await call(wt, 'status', {'worktree': 'feat-y'});

      expect(same, startsWith(prefix));
      expect(same, contains('## feat-x'));
      expect(other, startsWith('Error: '));
      expect(other, contains('feat-x'));
      expect(other, contains('feat-y'));
    });

    test('a path that is not a worktree with a branch is refused', () async {
      final ghost = p.join(repo, '.worktrees', 'ghost');
      await Directory(ghost).create();
      final detached = p.join(repo, '.worktrees', 'det');
      await git(['worktree', 'add', '-q', '--detach', detached]);

      final ghostStatus = await call(ghost, 'status');
      final detachedStatus = await call(detached, 'status');

      expect(ghostStatus, startsWith('Error: '));
      expect(ghostStatus, contains('.worktrees/ghost'));
      expect(ghostStatus, contains('worktree-list'));
      expect(detachedStatus, startsWith('Error: '));
      expect(detachedStatus, contains('detached'));
    });

    test('a sub-folder of the worktree runs in that worktree', () async {
      final status = await call(p.join(wt, 'pkg'), 'status');

      expect(status, startsWith(prefix));
      expect(status, contains('## feat-x'));
    });
  });

  group('worktree= from the main checkout', () {
    test('merge runs in the worktree', () async {
      final before = await mainState();

      final text = await call(repo, 'merge', {
        'branch': 'other',
        'worktree': 'feat-x',
      });

      expect(text, startsWith(prefix));
      expect(text, contains('Merged other into feat-x'));
      expect(await mainState(), before);
      expect(await readFile(wt, 'other.txt'), 'other\n');
    });

    test('stash, stash-pop and tag-create run in the worktree', () async {
      await writeFile(repo, 'a.txt', 'main change\n');
      await writeFile(wt, 'a.txt', 'wt change\n');

      final stashed = await call(repo, 'stash', {'worktree': 'feat-x'});
      expect(stashed, startsWith(prefix));
      expect(await git(['status', '--porcelain'], cwd: wt), isEmpty);
      expect(await readFile(repo, 'a.txt'), 'main change\n');

      final popped = await call(repo, 'stash-pop', {'worktree': 'feat-x'});
      expect(popped, startsWith(prefix));
      expect(await readFile(wt, 'a.txt'), 'wt change\n');

      final tagged = await call(repo, 'tag-create', {
        'tag': 't2',
        'worktree': 'feat-x',
      });
      expect(tagged, startsWith(prefix));
      expect(
        await git(['rev-parse', 't2']),
        await git(['rev-parse', 'feat-x']),
      );
    });

    test('merge without worktree still merges into main', () async {
      final text = await call(repo, 'merge', {'branch': 'other'});

      expect(text, startsWith('Merged other into main'));
      expect(await readFile(repo, 'other.txt'), 'other\n');
      expect(File(p.join(wt, 'other.txt')).existsSync(), isFalse);
    });
  });

  group('other registrations', () {
    test('a read-only server refuses a worktree project_dir', () async {
      final (process, readOnly) = await startServer(repo, readOnly: true);
      addTearDown(process.kill);

      final text = await call(wt, 'status', null, readOnly);

      expect(text, startsWith('Error: '));
      expect(text, contains('read-only'));
      expect(text, isNot(contains('## main')));
    });

    test('a server on a sub-folder project runs in the worktree', () async {
      final (process, onPkg) = await startServer(p.join(repo, 'pkg'));
      addTearDown(process.kill);
      final before = await mainState();
      await writeFile(wt, 'pkg/x.txt', 'x\n');

      final added = await call(p.join(wt, 'pkg'), 'add', {
        'files': ['x.txt'],
      }, onPkg);

      expect(added, startsWith(prefix));
      expect(
        await git(['status', '--porcelain', '-uall'], cwd: wt),
        'A  pkg/x.txt',
      );
      expect(await mainState(), before);
    });

    test('a server registered on the worktree is unchanged', () async {
      final (process, onWorktree) = await startServer(wt);
      addTearDown(process.kill);

      final status = await call(wt, 'status', null, onWorktree);
      final switched = await call(wt, 'branch-switch', {
        'branch': 'other',
      }, onWorktree);

      expect(status, startsWith('## feat-x'));
      expect(switched, 'Switched to branch: other');
      expect(await git(['rev-parse', '--abbrev-ref', 'HEAD']), 'main');
    });
  });
}
