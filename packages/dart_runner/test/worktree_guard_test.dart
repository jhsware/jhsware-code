@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:jhsware_code_shared_libs/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String worktree;
  late Process server;
  late McpStdioTestClient client;

  Future<String> callRunner(Map<String, dynamic> arguments) =>
      client.callTool('dart-runner', arguments);

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dart_runner_worktree_guard_');
    final repo = p.join(tmp.path, 'repo');
    worktree = p.join(repo, '.worktrees', 'fix-1');

    // The main checkout has a package config: the one Dart would wrongly
    // fall back to from a fresh worktree.
    File(p.join(repo, '.dart_tool', 'package_config.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages": []}');

    File(p.join(worktree, 'pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('name: guard_probe\nenvironment:\n  sdk: ^3.9.0\n');
    File(p.join(worktree, 'lib', 'probe.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('int answer() => 42;\n');

    server = await Process.start(Platform.resolvedExecutable, [
      'bin/dart_runner_mcp.dart',
      '--project-dir=$worktree',
    ]);
    client = McpStdioTestClient(server);
    await client.initialize(clientName: 'worktree-guard-test');
  });

  tearDown(() {
    server.kill();
    tmp.deleteSync(recursive: true);
  });

  test('fresh worktree: analyze is refused until pub-get has run', () async {
    final refused = await callRunner({
      'project_dir': worktree,
      'operation': 'analyze',
    });
    expect(refused, startsWith('Error: '));
    expect(refused, contains('no .dart_tool/package_config.json of its own'));
    expect(refused, contains('pub-get'));

    // Operations that do not read the package config stay available.
    final sessions = await callRunner({
      'project_dir': worktree,
      'operation': 'list_sessions',
    });
    expect(sessions, contains('"sessions"'));

    // The remedy itself is never refused.
    final pubGet = await callRunner({
      'project_dir': worktree,
      'operation': 'pub-get',
    });
    expect(pubGet, contains('Exit code: 0'));
    expect(
      File(p.join(worktree, '.dart_tool', 'package_config.json')).existsSync(),
      isTrue,
    );

    final analyzed = await callRunner({
      'project_dir': worktree,
      'operation': 'analyze',
    });
    expect(analyzed, isNot(contains('of its own')));
    expect(analyzed, contains('"status":"completed"'));
    expect(analyzed, contains('No issues found'));
  });
}
