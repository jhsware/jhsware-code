import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:jhsware_code_planner/planner_mcp.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:test/test.dart';

/// Decode the text payload of a CallToolResult.
String _resultText(CallToolResult r) => (r.content.first as TextContent).text;

void main() {
  group('PlannerConfig.parse', () {
    test('parses repeated project dirs and trims trailing slashes', () {
      final c = PlannerConfig.parse([
        '--project-dir=/a/one',
        '--project-dir=/b/two',
        '--server-url=https://h:9444///',
        '--token=abc',
      ]);
      expect(c.projectDirs, ['/a/one', '/b/two']);
      expect(c.serverUrl, 'https://h:9444');
      expect(c.token, 'abc');
      expect(c.insecure, isFalse);
    });

    test('--insecure flag', () {
      final c = PlannerConfig.parse([
        '--project-dir=/a',
        '--server-url=https://h',
        '--insecure',
      ]);
      expect(c.insecure, isTrue);
    });
  });

  group('dispatchPlanner mapping', () {
    late HttpServer server;
    late PlannerApiClient client;
    late PlannerConfig config;
    // Every request the mock server receives, as '<METHOD> <path>'.
    late List<String> requests;
    const projectDir = '/tmp/myproj';

    setUp(() async {
      requests = <String>[];
      server = await HttpServer.bind('127.0.0.1', 0);
      server.listen((req) async {
        final path =
            '${req.uri.path}'
            '${req.uri.hasQuery ? '?${req.uri.query}' : ''}';
        requests.add('${req.method} $path');
        final body = await utf8.decoder.bind(req).join();
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode({
            '_method': req.method,
            '_path': path,
            '_body': body.isEmpty ? null : jsonDecode(body),
            'ok': true,
          }),
        );
        await req.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      config = PlannerConfig.parse([
        '--project-dir=$projectDir',
        '--server-url=$base',
      ]);
      client = PlannerApiClient(baseUrl: base, client: http.Client());
    });

    tearDown(() async {
      client.close();
      await server.close(force: true);
    });

    Future<Map<String, dynamic>> call(Map<String, dynamic> args) async {
      final r = await dispatchPlanner(args, client, config);
      return jsonDecode(_resultText(r)) as Map<String, dynamic>;
    }

    Future<String> callText(Map<String, dynamic> args) async =>
        _resultText(await dispatchPlanner(args, client, config));

    test('list-projects is answered locally', () async {
      final r = await call({'operation': 'list-projects'});
      expect(r['count'], 1);
      expect((r['projects'] as List).first['project_name'], 'myproj');
    });

    test('rejects unknown project_dir', () async {
      final r = await dispatchPlanner(
        {'operation': 'show-task', 'project_dir': '/nope', 'id': 'x'},
        client,
        config,
      );
      expect(_resultText(r), startsWith('Error:'));
    });

    test('add-task -> POST /projects/myproj/tasks', () async {
      final r = await call({
        'operation': 'add-task',
        'project_dir': projectDir,
        'title': 'T',
        'status': 'todo',
      });
      expect(r['_method'], 'POST');
      expect(r['_path'], '/projects/myproj/tasks');
      expect(r['_body'], {'title': 'T', 'status': 'todo'});
      expect(r['project_dir'], projectDir);
    });

    test('show-task -> GET /projects/myproj/tasks/{id}', () async {
      final r = await call({
        'operation': 'show-task',
        'project_dir': projectDir,
        'id': 't1',
      });
      expect(r['_method'], 'GET');
      expect(r['_path'], '/projects/myproj/tasks/t1');
    });

    test('list-tasks builds query string', () async {
      final r = await call({
        'operation': 'list-tasks',
        'project_dir': projectDir,
        'status': 'todo',
        'limit': 5,
      });
      expect(r['_path'], '/projects/myproj/tasks?status=todo&limit=5');
    });

    test('add-step -> POST under the task', () async {
      final r = await call({
        'operation': 'add-step',
        'project_dir': projectDir,
        'task_id': 't1',
        'title': 'S',
      });
      expect(r['_method'], 'POST');
      expect(r['_path'], '/projects/myproj/tasks/t1/steps');
    });

    test('add-item-to-slate -> PUT linkage path', () async {
      final r = await call({
        'operation': 'add-item-to-slate',
        'project_dir': projectDir,
        'release_id': 's1',
        'item_id': 'i1',
      });
      expect(r['_method'], 'PUT');
      expect(r['_path'], '/projects/myproj/slates/s1/items/i1');
    });

    test('get-audit-trail -> GET audit path', () async {
      final r = await call({
        'operation': 'get-audit-trail',
        'project_dir': projectDir,
        'entity_type': 'task',
        'id': 't1',
      });
      expect(r['_method'], 'GET');
      expect(r['_path'], '/projects/myproj/audit/task/t1');
    });

    test(
      'create-project -> POST /projects with body, no project_dir needed',
      () async {
        final r = await call({
          'operation': 'create-project',
          'local_path': '/tmp/newproj',
          'name': 'New Proj',
        });
        expect(r['_method'], 'POST');
        expect(r['_path'], '/projects');
        expect(r['_body'], {'local_path': '/tmp/newproj', 'name': 'New Proj'});
        // The raw server JSON is returned without project_dir injection.
        expect(r.containsKey('project_dir'), isFalse);
      },
    );

    test('create-project omits name when not provided', () async {
      final r = await call({
        'operation': 'create-project',
        'local_path': '/tmp/newproj',
      });
      expect(r['_method'], 'POST');
      expect(r['_path'], '/projects');
      expect(r['_body'], {'local_path': '/tmp/newproj'});
    });

    test('create-project requires local_path', () async {
      final r = await dispatchPlanner(
        {'operation': 'create-project'},
        client,
        config,
      );
      expect(_resultText(r), 'Error: local_path is required');
    });

    test('create-project refuses a worktree root', () async {
      final text = await callText({
        'operation': 'create-project',
        'local_path': '/repo/.worktrees/feat-x',
      });
      expect(text, startsWith('Error: local_path is inside a git worktree'));
      expect(
        text,
        'Error: local_path is inside a git worktree '
        '(/repo/.worktrees/feat-x). '
        'Planner projects belong to the main checkout (/repo); '
        "use that project's project_dir instead of creating a new project.",
      );
    });

    test('create-project refuses a sub-folder of a worktree', () async {
      final text = await callText({
        'operation': 'create-project',
        'local_path': '/repo/.worktrees/feat-x/packages/app',
      });
      expect(text, startsWith('Error: local_path is inside a git worktree'));
      expect(text, contains('(/repo/.worktrees/feat-x/packages/app)'));
      expect(text, contains('main checkout (/repo/packages/app);'));
    });

    test('create-project sends no request when refused', () async {
      await callText({
        'operation': 'create-project',
        'local_path': '/repo/.worktrees/feat-x',
        'name': 'Feat X',
      });
      await callText({
        'operation': 'create-project',
        'local_path': '/repo/.worktrees/feat-x/packages/app',
      });
      expect(requests, isEmpty);
    });

    test('create-project forwards .worktrees-backup paths as today', () async {
      final r = await call({
        'operation': 'create-project',
        'local_path': '/repo/.worktrees-backup/x',
      });
      expect(r['_method'], 'POST');
      expect(r['_path'], '/projects');
      expect(r['_body'], {'local_path': '/repo/.worktrees-backup/x'});
      // The request recorder sees forwarded calls.
      expect(requests, ['POST /projects']);
    });

    test('create-project forwards a bare <root>/.worktrees path', () async {
      final r = await call({
        'operation': 'create-project',
        'local_path': '/repo/.worktrees',
      });
      expect(r['_method'], 'POST');
      expect(r['_path'], '/projects');
      expect(r['_body'], {'local_path': '/repo/.worktrees'});
    });

    test('unresolved worktree project_dir gets the worktree hint', () async {
      final text = await callText({
        'operation': 'show-task',
        'project_dir': '/other/.worktrees/feat-x',
        'id': 'x',
      });
      expect(
        text,
        startsWith('Error: project_dir must be one of: $projectDir'),
      );
      expect(
        text,
        contains(
          "This is a git worktree path: pass the main checkout's project_dir. "
          'Do not create a planner project for a worktree.',
        ),
      );
      expect(requests, isEmpty);
    });

    test('unresolved non-worktree project_dir has no worktree hint', () async {
      final text = await callText({
        'operation': 'show-task',
        'project_dir': '/nope',
        'id': 'x',
      });
      expect(text, 'Error: project_dir must be one of: $projectDir');
    });

    test('validOperations includes create-project', () {
      expect(validOperations, contains('create-project'));
    });
  });
}
