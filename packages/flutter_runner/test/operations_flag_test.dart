@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:jhsware_code_flutter_runner/src/flutter_tool_definition.dart';
import 'package:jhsware_code_shared_libs/testing.dart';
import 'package:test/test.dart';

/// `flutter-runner --operations=<list>`: only the listed operations plus
/// the session operations are listed and callable; an unknown name is a
/// start-up error.
void main() {
  late Directory tmp;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('flutter_runner_operations_');
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));

  Future<(Process, McpStdioTestClient)> startServer(List<String> flags) async {
    final server = await Process.start(Platform.resolvedExecutable, [
      'bin/flutter_runner_mcp.dart',
      ...flags,
      '--project-dir=${tmp.path}',
    ]);
    final client = McpStdioTestClient(server);
    await client.initialize(clientName: 'operations-flag-test');
    return (server, client);
  }

  group('--operations=pub-get,analyze,test', () {
    late Process server;
    late McpStdioTestClient client;

    setUpAll(() async {
      (server, client) = await startServer([
        '--operations=pub-get,analyze,test',
      ]);
    });

    tearDownAll(() => server.kill());

    Future<String> call(String operation, [Map<String, dynamic>? more]) =>
        client.callTool('flutter-runner', {
          'project_dir': tmp.path,
          'operation': operation,
          ...?more,
        });

    test('tools/list shows those plus the session operations', () async {
      expect(await client.operationEnum('flutter-runner'), [
        'analyze',
        'test',
        'pub-get',
        'get_output',
        'list_sessions',
        'cancel',
      ]);
      final tool = await client.describeTool('flutter-runner');
      final description = tool['description'] as String;
      for (final line in ['- run:', '- build:', '- clean:', 'pub-overrides']) {
        expect(description, isNot(contains(line)));
      }
      expect(description, contains('--operations'));
      final properties =
          (tool['inputSchema'] as Map)['properties'] as Map<String, dynamic>;
      expect(properties, isNot(contains('device')));
      expect(properties, isNot(contains('flavor')));
    });

    test('run, build, clean and pub-run are refused', () async {
      final refused = anyOf(
        startsWith('JSON-RPC error'),
        contains('started with --operations'),
      );
      expect(await call('run'), refused);
      expect(await call('build', {'target': 'apk'}), refused);
      expect(await call('clean'), refused);
      expect(await call('pub-run', {'target': 'build_runner'}), refused);
    });

    test('the session operations stay callable', () async {
      expect(await call('list_sessions'), contains('"sessions"'));
    });
  });

  test('an unknown name exits with code 1 and names it on stderr', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'bin/flutter_runner_mcp.dart',
      '--operations=pub-get,bogus',
      '--project-dir=${tmp.path}',
    ]);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('bogus'));
    expect(result.stderr, contains('Valid operations: analyze, test'));
  });

  test('without the flag every operation is listed', () async {
    final (server, client) = await startServer([]);
    addTearDown(server.kill);
    expect(
      await client.operationEnum('flutter-runner'),
      flutterValidOperations,
    );
    final tool = await client.describeTool('flutter-runner');
    expect(tool['description'], contains('Git worktrees'));
    final properties =
        (tool['inputSchema'] as Map)['properties'] as Map<String, dynamic>;
    expect(properties, contains('device'));
    expect(properties, contains('flavor'));
  });

  test('--help documents --operations', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'bin/flutter_runner_mcp.dart',
      '--help',
    ]);
    expect(result.exitCode, 0);
    expect(result.stderr, contains('--operations=a,b,c'));
  });
}
