@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:jhsware_code_architect/architect_mcp.dart';
import 'package:jhsware_code_shared_libs/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fake_architect.dart';

/// End to end over stdio: the real entry point, the token from the
/// environment, the fake architect_server (external-architect-mcp §8).
void main() {
  late Directory tmp;
  late String project;
  late FakeArchitect fake;
  late Process server;
  late McpStdioTestClient client;
  const token = 'secret-xyz';

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('architect_stdio_');
    project = p.join(tmp.path, 'billing_service');
    Directory(project).createSync();
    fake = await FakeArchitect.start();
    fake.answer(
      'GET',
      '/ext/v1/projects/-/brief',
      FakeAnswer.text('No guideline, pattern or target reaches this yet.\n'),
    );
    server = await Process.start(
      Platform.resolvedExecutable,
      [
        'bin/architect_mcp.dart',
        '--project-dir=$project',
        '--server-url=${fake.url}',
      ],
      environment: {
        'ARCHITECT_SERVER_TOKEN': token,
        // Whatever the developer's shell holds must not leak in.
        'ARCHITECT_SERVER_URL': '',
        'ARCHITECT_SERVER_CA_CERT': '',
        'ARCHITECT_SERVER_INSECURE': '',
      },
    );
    client = McpStdioTestClient(server);
    await client.initialize(clientName: 'architect-stdio-test');
  });

  tearDownAll(() async {
    server.kill();
    await fake.close();
    tmp.deleteSync(recursive: true);
  });

  test(
    'one tool, architect, with the §4 description and nine operations',
    () async {
      final tools = await client.listTools();
      expect(tools.map((t) => t['name']), ['architect']);
      expect(tools.single['description'], architectToolDescription);
      expect(await client.operationEnum('architect'), architectOperations);
    },
  );

  test(
    'get-brief reaches the server with the token from the environment',
    () async {
      final text = await client.callTool('architect', {
        'operation': 'get-brief',
        'project_dir': project,
      });
      expect(
        text,
        'Project dir: $project\n\n'
        'No guideline, pattern or target reaches this yet.\n',
      );
      final request = fake.requests.last;
      expect(request.path, '/ext/v1/projects/-/brief');
      expect(request.query, {'dir': project});
      expect(request.authorization, 'Bearer $token');
    },
  );

  test('an operation outside the enum is refused', () async {
    expect(
      await client.callTool('architect', {
        'operation': 'get-review',
        'project_dir': project,
      }),
      anyOf(
        startsWith('JSON-RPC error'),
        startsWith('Error: Invalid operation'),
      ),
    );
  });
}
