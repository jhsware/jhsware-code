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
/// The probe project resolves package:test with `pub get --offline`, from
/// the pub cache this workspace's own dev dependency fills.
void main() {
  late Directory tmp;
  late Process server;
  late McpStdioTestClient client;

  Future<String> call(String operation, [Map<String, dynamic>? more]) =>
      client.callTool('dart-runner', {
        'project_dir': tmp.path,
        'operation': operation,
        ...?more,
      });

  Future<Map<String, dynamic>> runTests([Map<String, dynamic>? more]) async =>
      jsonDecode(await call('test', more)) as Map<String, dynamic>;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('dart_runner_reporter_');
    File(p.join(tmp.path, 'pubspec.yaml')).writeAsStringSync(
      'name: reporter_probe\n'
      'environment:\n  sdk: ^3.9.0\n'
      'dev_dependencies:\n  test: any\n',
    );
    File(p.join(tmp.path, 'test', 'probe_test.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        "import 'package:test/test.dart';\n"
        'void main() {\n'
        "  test('adds', () => expect(1 + 1, 2));\n"
        "  test('compares', () => expect('actual', 'expected'));\n"
        '}\n',
      );

    server = await Process.start(Platform.resolvedExecutable, [
      'bin/dart_runner_mcp.dart',
      '--project-dir=${tmp.path}',
    ]);
    client = McpStdioTestClient(server);
    await client.initialize(clientName: 'test-reporter-test');

    final pubGet = await call('pub-get', {
      'args': ['--offline'],
    });
    expect(pubGet, contains('Exit code: 0'), reason: pubGet);
  });

  tearDownAll(() {
    server.kill();
    tmp.deleteSync(recursive: true);
  });

  test('tools/list offers the reporters, the default first', () async {
    final schema =
        (await client.describeTool('dart-runner'))['inputSchema'] as Map;
    final reporter = (schema['properties'] as Map)['reporter'] as Map;
    expect(reporter['enum'], testReporters);
    expect(testReporters.first, defaultTestReporter);
    expect(reporter['description'], contains('default: silent'));
  });

  test('without reporter: only the exit code, no failure details', () async {
    final result = await runTests();
    final output = result['output'] as String;

    expect(result['command'], contains('test --reporter silent'));
    expect(output, isNot(contains('compares [E]')));
    expect(output, isNot(contains('Expected:')));
    expect(output, contains('[Process exited with code: 1]'));
  });

  test('reporter: failures-only reports only the failing test', () async {
    final result = await runTests({'reporter': 'failures-only'});
    final output = result['output'] as String;

    expect(result['command'], contains('test --reporter failures-only'));
    expect(output, contains('compares [E]'));
    expect(output, contains("Expected: 'expected'"));
    expect(output, contains('Some tests failed.'));
    expect(output, isNot(contains(': adds')));
  });

  test('reporter: expanded lists the passing test too', () async {
    final result = await runTests({'reporter': 'expanded'});
    final output = result['output'] as String;

    expect(result['command'], contains('test --reporter expanded'));
    expect(output, contains(': adds'));
    expect(output, contains('compares [E]'));
  });

  test('an unknown reporter is refused before anything runs', () async {
    final refused = await call('test', {'reporter': 'compact'});
    expect(
      refused,
      anyOf(startsWith('JSON-RPC error'), contains('Invalid reporter')),
    );
    expect(await call('list_sessions'), isNot(contains('--reporter compact')));
  });
}
