@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:jhsware_code_shared_libs/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// A worktree path as `project_dir`, end to end through the real server.
///
/// The server is registered on the main checkout, so a `project_dir` of
/// `<repo>/.worktrees/<slug>` is an alias of it (resolveProjectDirAlias).
/// The filesystem tool must then read and write inside that worktree and
/// leave the main checkout alone.
///
/// Each test gets a fresh repository at the same path. `jhsware_code.yaml`
/// allows `lib` and `pkg` only. The worktree for `feat-x` at
/// `.worktrees/feat-x` has its own content in `lib/a.dart` and
/// `pkg/lib/p.dart`, and a file `lib/only_wt.dart` that the main checkout
/// lacks.
void main() {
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

  void writeFile(String root, String rel, String content) =>
      File(p.join(root, rel))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);

  String readFile(String root, String rel) =>
      File(p.join(root, rel)).readAsStringSync();

  bool exists(String root, String rel) =>
      FileSystemEntity.typeSync(p.join(root, rel)) !=
      FileSystemEntityType.notFound;

  /// Working tree status of the main checkout (empty when untouched).
  Future<String> mainStatus() => git(['status', '--porcelain', '-uall']);

  Future<(Process, McpStdioTestClient)> startServer(
    String projectDir, {
    bool readOnly = false,
  }) async {
    final process = await Process.start(Platform.resolvedExecutable, [
      'bin/filesystem_mcp.dart',
      if (readOnly) '--read-only',
      '--project-dir=$projectDir',
    ]);
    final started = McpStdioTestClient(process);
    await started.initialize(clientName: 'filesystem-worktree-project-dir');
    return (process, started);
  }

  Future<String> call(
    String projectDir,
    String operation, [
    Map<String, dynamic>? more,
    McpStdioTestClient? on,
  ]) => (on ?? client).callTool('filesystem', {
    'project_dir': projectDir,
    'operation': operation,
    ...?more,
  });

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('filesystem_wt_project_dir_');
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
    writeFile(repo, 'jhsware_code.yaml', 'filesystem:\n  - lib\n  - pkg\n');
    writeFile(repo, 'lib/a.dart', 'main a\nline2\nline3\n');
    writeFile(repo, 'pkg/lib/p.dart', 'main p\n');
    writeFile(repo, 'secret/s.dart', 'main secret\n');
    await git(['add', '-A']);
    await git(['commit', '-q', '-m', 'Initial commit']);
    await File(
      p.join(repo, '.git', 'info', 'exclude'),
    ).writeAsString('/.worktrees/\n', mode: FileMode.append);

    await git(['worktree', 'add', '-q', '-b', 'feat-x', wt]);
    writeFile(wt, 'lib/a.dart', 'worktree a\nline2\nline3\n');
    writeFile(wt, 'lib/only_wt.dart', 'only in the worktree\n');
    writeFile(wt, 'pkg/lib/p.dart', 'worktree p\n');
    writeFile(wt, 'secret/s.dart', 'worktree secret\n');
  });

  group('project_dir is the worktree, server is on the main checkout', () {
    test('read-file reads the worktree copy', () async {
      final text = await call(wt, 'read-file', {'path': 'lib/a.dart'});

      expect(text, contains('worktree a'));
      expect(text, isNot(contains('main a')));
    });

    test('read-files reads the worktree copies', () async {
      final text = await call(wt, 'read-files', {
        'path': 'lib/a.dart,lib/only_wt.dart',
      });

      expect(text, contains('worktree a'));
      expect(text, contains('only in the worktree'));
      expect(text, isNot(contains('main a')));
      expect(text, isNot(contains('Error')));
    });

    test('edit-file edits the worktree copy, not the main checkout', () async {
      final text = await call(wt, 'edit-file', {
        'path': 'lib/a.dart',
        'content': 'edited',
        'startLine': 1,
        'endLine': 1,
      });

      expect(text, isNot(contains('rror')));
      expect(readFile(wt, 'lib/a.dart'), 'edited\nline2\nline3\n');
      expect(readFile(repo, 'lib/a.dart'), 'main a\nline2\nline3\n');
      expect(await mainStatus(), isEmpty);
    });

    test('create-file creates the file in the worktree', () async {
      final text = await call(wt, 'create-file', {
        'path': 'lib/new.dart',
        'content': 'new\n',
      });

      expect(text, contains('Created file: lib/new.dart'));
      expect(readFile(wt, 'lib/new.dart'), 'new\n');
      expect(exists(repo, 'lib/new.dart'), isFalse);
      expect(await mainStatus(), isEmpty);
    });

    test('create-directory creates the directory in the worktree', () async {
      await call(wt, 'create-directory', {'path': 'lib/sub'});

      expect(Directory(p.join(wt, 'lib', 'sub')).existsSync(), isTrue);
      expect(exists(repo, 'lib/sub'), isFalse);
    });

    test('extract moves lines between worktree files', () async {
      await call(wt, 'extract', {
        'path': 'lib/a.dart',
        'destination': 'lib/moved.dart',
        'startLine': 2,
        'endLine': 3,
      });

      expect(readFile(wt, 'lib/a.dart'), 'worktree a\n');
      expect(readFile(wt, 'lib/moved.dart'), contains('line2\nline3'));
      expect(readFile(repo, 'lib/a.dart'), 'main a\nline2\nline3\n');
      expect(exists(repo, 'lib/moved.dart'), isFalse);
      expect(await mainStatus(), isEmpty);
    });

    test('list-content lists the worktree, relative to project_dir', () async {
      final text = await call(wt, 'list-content', {'path': 'lib'});

      final paths = [for (final line in text.split('\n')) line.split(' ').first]
        ..sort();
      expect(paths, ['lib/a.dart', 'lib/only_wt.dart']);
    });

    test(
      'search-text searches the worktree, relative to project_dir',
      () async {
        final found = jsonDecode(
          await call(wt, 'search-text', {'path': 'lib', 'pattern': 'worktree'}),
        );
        expect([for (final m in found as List) m['file']]..sort(), [
          'lib/a.dart',
          'lib/only_wt.dart',
        ]);

        final inMain = await call(wt, 'search-text', {
          'path': 'lib',
          'pattern': 'main',
        });
        expect(jsonDecode(inMain), isEmpty);
      },
    );

    test('the allowed paths of the registered project apply', () async {
      final read = await call(wt, 'read-file', {'path': 'secret/s.dart'});
      expect(read, contains('Not allowed'));
      expect(read, isNot(contains('secret\n')));

      final created = await call(wt, 'create-file', {
        'path': 'secret/new.dart',
        'content': 'x',
      });
      expect(created, contains('Not allowed'));
      expect(exists(wt, 'secret/new.dart'), isFalse);
      expect(exists(repo, 'secret/new.dart'), isFalse);
    });

    test('a folder inside the worktree is the base for paths', () async {
      final dir = p.join(wt, 'pkg');

      final read = await call(dir, 'read-file', {'path': 'lib/p.dart'});
      expect(read, contains('worktree p'));

      final listed = await call(dir, 'list-content', {'path': '.'});
      expect(listed, contains('lib/p.dart'));
      expect(listed, isNot(contains('pkg/lib/p.dart')));

      await call(dir, 'create-file', {'path': 'lib/q.dart', 'content': 'q'});
      expect(readFile(wt, 'pkg/lib/q.dart'), 'q');
      expect(exists(repo, 'pkg/lib/q.dart'), isFalse);
    });

    test('a .worktrees path is refused: paths are relative to the worktree, '
        'not to the main checkout', () async {
      final text = await call(wt, 'read-file', {
        'path': '.worktrees/feat-x/lib/a.dart',
      });

      expect(text, contains('.worktrees paths are not available'));
      expect(text, isNot(contains('worktree a')));
    });

    test('an absolute path into the main checkout is refused with the call '
        'to make', () async {
      final text = await call(wt, 'read-file', {
        'path': p.join(repo, 'lib', 'a.dart'),
      });

      expect(text, contains('project_dir="$repo"'));
      expect(text, contains('path="lib/a.dart"'));
      expect(text, isNot(contains('main a')));
    });

    test('a folder that is not a worktree is refused, and the main checkout '
        'is not used instead', () async {
      final missing = p.join(repo, '.worktrees', 'nope');
      final plain = p.join(repo, '.worktrees', 'plain');
      writeFile(plain, 'lib/a.dart', 'plain a\n');

      for (final dir in [missing, plain]) {
        final read = await call(dir, 'read-file', {'path': 'lib/a.dart'});
        expect(read, contains('project_dir'), reason: dir);
        expect(read, isNot(contains('main a')), reason: dir);
        expect(read, isNot(contains('plain a')), reason: dir);

        final created = await call(dir, 'create-file', {
          'path': 'lib/new.dart',
          'content': 'new',
        });
        expect(created, isNot(contains('Created file')), reason: dir);
        expect(exists(dir, 'lib/new.dart'), isFalse, reason: dir);
        expect(exists(repo, 'lib/new.dart'), isFalse, reason: dir);
      }
      expect(await mainStatus(), isEmpty);
    });

    test('a folder that does not exist in the worktree is refused', () async {
      final dir = p.join(wt, 'lib', 'missing');

      final created = await call(dir, 'create-file', {
        'path': 'new.dart',
        'content': 'new',
      });

      expect(created, contains('project_dir'));
      expect(created, isNot(contains('Created file')));
      expect(exists(wt, 'lib/missing'), isFalse);
      expect(exists(repo, 'lib/missing'), isFalse);
    });

    test('a .worktrees folder below the repository root is not a worktree, '
        'also when its name matches one', () async {
      final dir = p.join(repo, 'pkg', '.worktrees', 'feat-x');
      writeFile(dir, 'lib/p.dart', 'nested p\n');

      final read = await call(dir, 'read-file', {'path': 'lib/p.dart'});

      expect(read, contains('project_dir'));
      for (final content in ['nested p', 'worktree p', 'main p']) {
        expect(read, isNot(contains(content)));
      }
    });

    test('a sub-folder project: its folder in the worktree is used', () async {
      final (process, onSubFolder) = await startServer(p.join(repo, 'pkg'));
      addTearDown(process.kill);
      final dir = p.join(wt, 'pkg');

      final read = await call(dir, 'read-file', {
        'path': 'lib/p.dart',
      }, onSubFolder);
      expect(read, contains('worktree p'));

      await call(dir, 'create-file', {
        'path': 'lib/q.dart',
        'content': 'q',
      }, onSubFolder);
      expect(readFile(wt, 'pkg/lib/q.dart'), 'q');
      expect(exists(repo, 'pkg/lib/q.dart'), isFalse);

      // The checkout root is above the registered project: not served.
      final above = await call(wt, 'read-file', {
        'path': 'pkg/lib/p.dart',
      }, onSubFolder);
      expect(above, contains('project_dir must be one of'));
    });
  });

  group('unchanged', () {
    test('main checkout as project_dir reads and edits the main checkout, '
        'and .worktrees/<slug>/<path> addresses the worktree', () async {
      final main = await call(repo, 'read-file', {'path': 'lib/a.dart'});
      expect(main, contains('main a'));

      final viaPath = await call(repo, 'read-file', {
        'path': '.worktrees/feat-x/lib/a.dart',
      });
      expect(viaPath, contains('worktree a'));

      await call(repo, 'create-file', {
        'path': '.worktrees/feat-x/lib/new.dart',
        'content': 'new',
      });
      expect(readFile(wt, 'lib/new.dart'), 'new');
      expect(exists(repo, 'lib/new.dart'), isFalse);

      final listed = await call(repo, 'list-content', {
        'path': '.worktrees/feat-x/lib',
      });
      expect(listed, contains('.worktrees/feat-x/lib/only_wt.dart'));
    });

    test('a server registered on the worktree serves the worktree for both '
        'spellings of project_dir', () async {
      final (process, onWorktree) = await startServer(wt);
      addTearDown(process.kill);

      for (final dir in [wt, repo]) {
        final read = await call(dir, 'read-file', {
          'path': 'lib/a.dart',
        }, onWorktree);
        expect(read, contains('worktree a'), reason: dir);
      }

      await call(repo, 'create-file', {
        'path': 'lib/new.dart',
        'content': 'new',
      }, onWorktree);
      expect(readFile(wt, 'lib/new.dart'), 'new');
      expect(exists(repo, 'lib/new.dart'), isFalse);
    });

    test('a read-only server refuses a worktree path as project_dir and '
        'reads only the folder it was started on', () async {
      final (process, readOnly) = await startServer(repo, readOnly: true);
      addTearDown(process.kill);

      final refused = await call(wt, 'read-file', {
        'path': 'lib/a.dart',
      }, readOnly);
      expect(refused, contains('read-only'));
      expect(refused, contains(repo));
      expect(refused, isNot(contains('main a')));
      expect(refused, isNot(contains('worktree a')));

      final main = await call(repo, 'read-file', {
        'path': 'lib/a.dart',
      }, readOnly);
      expect(main, contains('main a'));
    });
  });
}
