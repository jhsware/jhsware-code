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

/// End-to-end: a flutter-runner registered on the MAIN checkout resolves
/// `working_dir=.worktrees/<slug>` into the git worktree. Only refusal
/// paths are tested: they return before FVM resolution or any flutter
/// command, so no Flutter SDK is needed.
void main() {
  late Directory tmp;
  // On macOS the temp dir may be a symlinked path (/var -> /private/var).
  // The same spelling is used for --project-dir, project_dir and asserts.
  late String repo;
  late String worktree;
  late Process server;
  late McpStdioTestClient client;

  Future<String> callRunner(Map<String, dynamic> arguments) =>
      client.callTool('flutter-runner', arguments);

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('flutter_runner_worktree_wd_');
    repo = p.join(tmp.path, 'repo');
    File(p.join(repo, 'pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('name: wt_probe\nenvironment:\n  sdk: ^3.9.0\n');
    await _git(repo, ['init', '-q']);
    await _git(repo, ['add', '.']);
    await _git(repo, ['commit', '-q', '-m', 'init']);
    worktree = p.join(repo, '.worktrees', 'feat-x');
    await _git(repo, ['worktree', 'add', '-q', worktree, '-b', 'feat-x']);

    server = await Process.start(Platform.resolvedExecutable, [
      'bin/flutter_runner_mcp.dart',
      '--project-dir=$repo',
    ]);
    client = McpStdioTestClient(server);
    await client.initialize(clientName: 'worktree-working-dir-test');
  });

  tearDownAll(() {
    server.kill();
    tmp.deleteSync(recursive: true);
  });

  test('working_dir=.worktrees/<slug> hits the package-config guard', () async {
    final refused = await callRunner({
      'project_dir': repo,
      'working_dir': '.worktrees/feat-x',
      'operation': 'analyze',
    });
    expect(refused, startsWith('Error: '));
    expect(refused, contains('pub-get'));
    // The guard names the worktree checkout, so working_dir resolved there.
    expect(refused, contains(worktree));
  });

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
      'operation': 'analyze',
    });
    expect(missing, startsWith('Error: '));
    expect(missing, contains('worktree-create'));
    expect(
      Directory(p.join(repo, '.worktrees', 'missing')).existsSync(),
      isFalse,
    );
  });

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

  test('gen-l10n is a registered operation', () async {
    // The worktree-alias refusal runs after operation validation, so
    // reaching it proves gen-l10n is accepted without needing a Flutter SDK.
    final refused = await callRunner({
      'project_dir': worktree,
      'operation': 'gen-l10n',
    });
    expect(refused, startsWith('Error: '));
    expect(refused, isNot(contains('Invalid operation')));
    expect(refused, contains('working_dir=".worktrees/feat-x"'));
  });
}
