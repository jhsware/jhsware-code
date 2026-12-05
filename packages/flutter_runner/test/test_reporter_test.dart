@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:jhsware_code_shared_libs/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The `reporter` argument of the `test` operation: silent by default, one
/// of [testReporters] when given, anything else refused.
///
/// No Flutter SDK is needed: the server finds a fake `flutter` first on its
/// PATH, which prints the arguments it was called with. The project has no
/// `.fvm`, so the server runs plain `flutter`.
void main() {
  late Directory tmp;
  late String project;
  late String fakeBin;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('flutter_runner_reporter_');
    project = p.join(tmp.path, 'project');
    Directory(project).createSync();
    fakeBin = p.join(tmp.path, 'bin');
    final flutter = File(p.join(fakeBin, 'flutter'))
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\necho "fake flutter \$*"\n');
    final chmod = await Process.run('chmod', ['+x', flutter.path]);
    expect(chmod.exitCode, 0, reason: '${chmod.stderr}');
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));

  Future<(Process, McpStdioTestClient)> startServer(List<String> flags) async {
    final server = await Process.start(
      Platform.resolvedExecutable,
      ['bin/flutter_runner_mcp.dart', ...flags, '--project-dir=$project'],
      environment: {'PATH': '$fakeBin:${Platform.environment['PATH']}'},
    );
    final client = McpStdioTestClient(server);
    await client.initialize(clientName: 'test-reporter-test');
    return (server, client);
  }

  group('a server with every operation', () {
    late Process server;
    late McpStdioTestClient client;

    setUpAll(() async => (server, client) = await startServer([]));

    tearDownAll(() => server.kill());

    Future<String> callTest([Map<String, dynamic>? more]) => client.callTool(
      'flutter-runner',
      {'project_dir': project, 'operation': 'test', ...?more},
    );

    Future<String> testOutput([Map<String, dynamic>? more]) async {
      final result = jsonDecode(await callTest(more)) as Map<String, dynamic>;
      return result['output'] as String;
    }

    test('tools/list offers the reporters, the default first', () async {
      final schema =
          (await client.describeTool('flutter-runner'))['inputSchema'] as Map;
      final reporter = (schema['properties'] as Map)['reporter'] as Map;
      expect(reporter['enum'], testReporters);
      expect(testReporters.first, defaultTestReporter);
      expect(reporter['description'], contains('default: silent'));
    });

    test('without reporter: flutter test --reporter silent', () async {
      expect(
        await testOutput(),
        contains('fake flutter test --reporter silent'),
      );
    });

    test('a given reporter comes before target and args', () async {
      final output = await testOutput({
        'reporter': 'failures-only',
        'target': 'test/a_test.dart',
        'args': ['--name', 'x'],
      });
      expect(
        output,
        contains(
          'fake flutter test --reporter failures-only test/a_test.dart --name x',
        ),
      );
    });

    test('an unknown reporter is refused before anything runs', () async {
      final refused = await callTest({'reporter': 'compact'});
      expect(
        refused,
        anyOf(startsWith('JSON-RPC error'), contains('Invalid reporter')),
      );
      expect(refused, isNot(contains('fake flutter')));
    });
  });

  test('without the test operation, reporter is not listed', () async {
    final (server, client) = await startServer([
      '--operations=pub-get,analyze',
    ]);
    addTearDown(server.kill);
    final schema =
        (await client.describeTool('flutter-runner'))['inputSchema'] as Map;
    expect(schema['properties'] as Map, isNot(contains('reporter')));
  });
}
