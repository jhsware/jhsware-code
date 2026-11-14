@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:jhsware_code_shared_libs/testing.dart';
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

/// End-to-end: a dart-runner registered on the MAIN checkout runs commands
/// inside a git worktree with `working_dir=.worktrees/<slug>`.
void main() {
  late Directory tmp;
  // On macOS the temp dir may be a symlinked path (/var -> /private/var).
  // The same spelling is used for --project-dir, project_dir and asserts.
  late String repo;
  late String worktree;
  late Process server;
  late McpStdioTestClient client;

  Future<String> callRunner(Map<String, dynamic> arguments) =>
      client.callTool('dart-runner', arguments);

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('dart_runner_worktree_wd_');
    repo = p.join(tmp.path, 'repo');
    File(p.join(repo, 'pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('name: wt_probe\nenvironment:\n  sdk: ^3.9.0\n');
    File(p.join(repo, 'bin', 'probe.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync("void main() => print('probe-from-main');\n");
    await _git(repo, ['init', '-q']);
    await _git(repo, ['add', '.']);
    await _git(repo, ['commit', '-q', '-m', 'init']);
    worktree = p.join(repo, '.worktrees', 'feat-x');
    await _git(repo, ['worktree', 'add', '-q', worktree, '-b', 'feat-x']);
    File(
      p.join(worktree, 'bin', 'probe.dart'),
    ).writeAsStringSync("void main() => print('probe-from-worktree');\n");

    server = await Process.start(Platform.resolvedExecutable, [
      'bin/dart_runner_mcp.dart',
      '--project-dir=$repo',
    ]);
    client = McpStdioTestClient(server);
    await client.initialize(clientName: 'worktree-working-dir-test');
  });

  tearDownAll(() {
    server.kill();
    tmp.deleteSync(recursive: true);
  });

  test(
    'working_dir=.worktrees/<slug> runs in the worktree after pub-get',
    () async {
      final args = {'project_dir': repo, 'working_dir': '.worktrees/feat-x'};

      // The package-config guard applies inside the worktree.
      final refused = await callRunner({...args, 'operation': 'analyze'});
      expect(refused, startsWith('Error: '));
      expect(refused, contains('pub-get'));

      final pubGet = await callRunner({...args, 'operation': 'pub-get'});
      expect(pubGet, contains('Exit code: 0'));
      expect(
        File(
          p.join(worktree, '.dart_tool', 'package_config.json'),
        ).existsSync(),
        isTrue,
      );
      // The main checkout is not touched.
      expect(Directory(p.join(repo, '.dart_tool')).existsSync(), isFalse);

      final run = await callRunner({
        ...args,
        'operation': 'run',
        'target': 'bin/probe.dart',
      });
      expect(run, contains('probe-from-worktree'));
      expect(run, isNot(contains('probe-from-main')));

      final analyzed = await callRunner({...args, 'operation': 'analyze'});
      expect(analyzed, contains('"status":"completed"'));
    },
  );

  test(
    'a worktree project_dir aliased to the main checkout is refused',
    () async {
      final refused = await callRunner({
        'project_dir': worktree,
        'operation': 'analyze',
      });
      expect(refused, startsWith('Error: '));
      expect(refused, contains('working_dir=".worktrees/feat-x"'));
      expect(refused, contains('project_dir="$repo"'));

      // Operations that run no command stay available.
      final sessions = await callRunner({
        'project_dir': worktree,
        'operation': 'list_sessions',
      });
      expect(sessions, contains('"sessions"'));
    },
  );

  test('bare .worktrees and a missing worktree are refused', () async {
    final bare = await callRunner({
      'project_dir': repo,
      'working_dir': '.worktrees',
      'operation': 'analyze',
    });
    expect(bare, startsWith('Error: '));
    expect(bare, contains('worktree-list'));

    final missing = await callRunner({
      'project_dir': repo,
      'working_dir': '.worktrees/missing',
      'operation': 'pub-get',
    });
    expect(missing, startsWith('Error: '));
    expect(missing, contains('worktree-create'));
    expect(
      Directory(p.join(repo, '.worktrees', 'missing')).existsSync(),
      isFalse,
    );
  });
}
