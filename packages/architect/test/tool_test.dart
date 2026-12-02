import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:jhsware_code_architect/architect_mcp.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fake_architect.dart';

String _text(CallToolResult r) => (r.content.first as TextContent).text;

/// dispatchArchitect against an in-process fake architect_server: every
/// operation's route, arguments and text (external-architect-mcp §4, §5).
/// Errors, retries and timeouts are in tool_errors_test.dart.
void main() {
  late Directory tmp;
  late String project;
  late FakeArchitect fake;
  late ArchitectApiClient client;
  late ArchitectConfig config;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('architect_tool_');
    project = p.join(tmp.path, 'billing_service');
    Directory(project).createSync();
    fake = await FakeArchitect.start();
    config = ArchitectConfig.parse(
      ['--project-dir=$project', '--server-url=${fake.url}', '--token=tok'],
      env: {'HOME': tmp.path},
    );
    client = ArchitectApiClient(
      baseUrl: fake.url,
      client: http.Client(),
      token: 'tok',
    );
  });

  tearDown(() async {
    client.close();
    await fake.close();
    tmp.deleteSync(recursive: true);
  });

  Future<String> call(Map<String, dynamic> args) async =>
      _text(await dispatchArchitect(args, client, config));

  Future<String> callOp(String op, [Map<String, dynamic>? more]) =>
      call({'operation': op, 'project_dir': project, ...?more});

  RecordedRequest only() {
    expect(fake.requests, hasLength(1));
    return fake.requests.single;
  }

  group('operations', () {
    test(
      'get-brief: text passed through unchanged, ?dir= and options',
      () async {
        const brief = 'billing_service is held to:\n\n- G-01 Auth — x\n';
        fake.answer('GET', '/ext/v1/projects/-/brief', FakeAnswer.text(brief));
        final text = await callOp('get-brief', {
          'depth': 'full',
          'lang': 'dart',
          'fw': 'shelf',
        });
        expect(text, 'Project dir: $project\n\n$brief');
        final r = only();
        expect(r.method, 'GET');
        expect(r.query, {
          'dir': project,
          'depth': 'full',
          'lang': 'dart',
          'fw': 'shelf',
        });
        expect(r.authorization, 'Bearer tok');
        expect(r.accept, 'text/plain');
      },
    );

    test('get-project: this project by ?dir=, as text', () async {
      fake.answer(
        'GET',
        '/ext/v1/projects/-',
        FakeAnswer.json({
          'id': 'billing_service',
          'name': 'Billing',
          'kind': 'service',
          'classes': ['web service'],
          'ecosystems': ['payments'],
          'purpose': 'Bills customers.',
          'depends_on': ['ledger', 'auth'],
          'depended_on_by': [],
        }),
      );
      expect(
        await callOp('get-project'),
        'Project dir: $project\n\n'
        'Billing (billing_service)\n'
        'Kind: service\n'
        'Classes: web service\n'
        'Ecosystems: payments\n'
        'Purpose: Bills customers.\n'
        'Depends on: ledger, auth\n'
        'Depended on by: none',
      );
      expect(only().query, {'dir': project});
      expect(only().accept, 'application/json');
    });

    test('get-project project=<id>: another project, no ?dir=', () async {
      fake.answer(
        'GET',
        '/ext/v1/projects/orders_api',
        FakeAnswer.json({'id': 'orders_api', 'name': 'orders_api'}),
      );
      final text = await callOp('get-project', {'project': 'orders_api'});
      expect(text, contains('\n\norders_api\nKind: not set\nClasses: none'));
      expect(only().query, isEmpty);
    });

    test('list-documents: one line per item, More: start_at=', () async {
      fake.answer(
        'GET',
        '/ext/v1/documents',
        FakeAnswer.json({
          'documents': [
            {
              'code': 'G-01',
              'kind': 'guideline',
              'title': 'Authenticate every request',
              'summary': 'Every route checks\nthe token.',
              'langs': ['dart'],
              'fws': [],
            },
            {
              'code': 'P-08',
              'kind': 'pattern',
              'title': 'Retry with backoff',
              'summary': '',
              'langs': [],
              'fws': [],
            },
          ],
          'count': 2,
          'total': 40,
          'start_at': 28,
          'limit': 2,
          'has_more': true,
        }),
      );
      final text = await callOp('list-documents', {
        'kind': 'guideline',
        'tag': 'security',
        'start_at': 28,
        'limit': 2,
      });
      expect(
        text,
        'Project dir: $project\n\n'
        'G-01  guideline  Authenticate every request — Every route checks '
        'the token.  [dart]\n'
        'P-08  pattern  Retry with backoff\n'
        'More: start_at=30',
      );
      expect(only().query, {
        'dir': project,
        'kind': 'guideline',
        'tag': 'security',
        'start_at': '28',
        'limit': '2',
      });
    });

    test('list-documents all=true: no project; limit at most 100', () async {
      fake.answer(
        'GET',
        '/ext/v1/documents',
        FakeAnswer.json({'documents': [], 'has_more': false}),
      );
      final text = await callOp('list-documents', {'all': true, 'limit': 500});
      expect(text, endsWith('\n\nNo published guideline or pattern found.'));
      expect(only().query, {'limit': '100'});
    });

    test('get-document: the published text, unchanged', () async {
      const doc =
          'G-02 Log in JSON (revision B)\nOne line per event.\n\nBody\n';
      fake.answer('GET', '/ext/v1/documents/G-02', FakeAnswer.text(doc));
      final text = await callOp('get-document', {'document': ' G-02 '});
      expect(text, 'Project dir: $project\n\n$doc');
      expect(only().query, isEmpty);
      expect(only().accept, 'text/plain');
    });

    test('list-targets: the project state in each', () async {
      fake.answer(
        'GET',
        '/ext/v1/projects/-/targets',
        FakeAnswer.json({
          'targets': [
            {'code': 'T-01', 'title': 'Structured logs', 'state': 'none'},
            {'code': 'T-02', 'title': 'Retry', 'state': 'item'},
            {'code': 'T-03', 'title': 'Auth', 'state': 'met'},
          ],
          'count': 3,
          'start_at': 0,
          'has_more': false,
        }),
      );
      expect(
        await callOp('list-targets'),
        'Project dir: $project\n\n'
        'T-01  not met (no item yet)  Structured logs\n'
        'T-02  not met (item in Planner)  Retry\n'
        'T-03  met  Auth',
      );
      expect(only().query, {'dir': project});
    });

    test('get-target: why and references', () async {
      fake.answer(
        'GET',
        '/ext/v1/targets/T-01',
        FakeAnswer.json({
          'code': 'T-01',
          'title': 'Structured logs',
          'why': 'Ops cannot search the logs.',
          'why_pending': false,
          'refs': [
            {'code': 'G-02', 'kind': 'guideline', 'title': 'Log in JSON'},
          ],
        }),
      );
      expect(
        await callOp('get-target', {'target': 'T-01'}),
        'Project dir: $project\n\n'
        'T-01  Structured logs\n'
        'Why: Ops cannot search the logs.\n'
        'References:\n'
        '  G-02  guideline  Log in JSON',
      );
    });

    test('get-target: a why still copied from a finding is left out', () async {
      fake.answer(
        'GET',
        '/ext/v1/targets/T-04',
        FakeAnswer.json({
          'code': 'T-04',
          'title': 'X',
          'why': null,
          'why_pending': true,
          'refs': [],
        }),
      );
      expect(
        await callOp('get-target', {'target': 'T-04'}),
        endsWith(
          'T-04  X\nWhy: not yet written by the architect.\n'
          'References: none',
        ),
      );
    });

    test('send-message: POST with dir in the body; Sent as <code>', () async {
      fake.answer(
        'POST',
        '/ext/v1/messages',
        FakeAnswer.json({'id': 'u1', 'code': 'M-012'}, status: 201),
      );
      final text = await callOp('send-message', {
        'category': 'conflict',
        'subject': 'G-02 cannot apply here',
        'body': 'The logger is **fixed** by the host.',
        'refs': ['G-02', ' T-01 '],
      });
      expect(text, 'Project dir: $project\n\nSent as M-012.');
      final r = only();
      expect(r.method, 'POST');
      expect(r.contentType, startsWith('application/json'));
      expect(r.json, {
        'dir': project,
        'category': 'conflict',
        'subject': 'G-02 cannot apply here',
        'body': 'The logger is **fixed** by the host.',
        'refs': ['G-02', 'T-01'],
      });
    });

    test('send-message: a resend (200) reports the earlier code', () async {
      fake.answer(
        'POST',
        '/ext/v1/messages',
        FakeAnswer.json({'id': 'u1', 'code': 'M-012'}),
      );
      final text = await callOp('send-message', {
        'category': 'gap',
        'subject': 's',
        'body': 'b',
        'refs': 'G-02, T-01',
      });
      expect(text, endsWith('Sent as M-012.'));
      expect((only().json as Map)['refs'], ['G-02', 'T-01']);
    });

    test('message-status: the inbox.md §6 layout', () async {
      fake.answer(
        'GET',
        '/ext/v1/messages/M-012',
        FakeAnswer.json({
          'code': 'M-012',
          'status': 'closed',
          'resolution': 'converted',
          'resolution_note': 'Good catch. Drafted as a pattern.',
          'became': [
            {
              'type': 'document',
              'code': 'P-08',
              'label': 'Retry with backoff (draft)',
            },
            {'type': 'review', 'label': 'billing_service, security'},
            {'type': 'map'},
          ],
        }),
      );
      expect(
        await callOp('message-status', {'message': 'M-012'}),
        'Project dir: $project\n\n'
        'M-012  closed, converted\n'
        'Went to: P-08 Retry with backoff (draft), billing_service, '
        'security, map\n'
        'Note: Good catch. Drafted as a pattern.',
      );
    });

    test('message-status: an open message is one line', () async {
      fake.answer(
        'GET',
        '/ext/v1/messages/M-013',
        FakeAnswer.json({'code': 'M-013', 'status': 'open'}),
      );
      expect(
        await callOp('message-status', {'message': 'M-013'}),
        'Project dir: $project\n\nM-013  open',
      );
    });

    test('list-projects: answered locally, also unconfigured', () async {
      expect(await call({'operation': 'list-projects'}), project);
      final bare = ArchitectConfig.parse(
        ['--project-dir=$project'],
        env: {'HOME': tmp.path},
      );
      final text = _text(
        await dispatchArchitect(
          {'operation': 'list-projects', 'project_dir': project},
          client,
          bare,
        ),
      );
      expect(text, project);
      expect(fake.requests, isEmpty);
    });
  });

  group('project_dir', () {
    test('a worktree path resolves to the main checkout', () async {
      fake.answer('GET', '/ext/v1/projects/-/brief', FakeAnswer.text('b'));
      final text = await call({
        'operation': 'get-brief',
        'project_dir': p.join(project, '.worktrees', 'feat-x'),
      });
      expect(text, 'Project dir: $project\n\nb');
      expect(only().query, {'dir': project});
    });

    test(
      'a registered worktree is sent to the server as its main checkout',
      () async {
        final worktree = p.join(project, '.worktrees', 'feat-x');
        Directory(worktree).createSync(recursive: true);
        config = ArchitectConfig.parse(
          [
            '--project-dir=$worktree',
            '--server-url=${fake.url}',
            '--token=tok',
          ],
          env: {'HOME': tmp.path},
        );
        fake.answer('GET', '/ext/v1/projects/-/brief', FakeAnswer.text('b'));
        final text = await call({
          'operation': 'get-brief',
          'project_dir': worktree,
        });
        expect(text, 'Project dir: $worktree\n\nb');
        expect(only().query, {'dir': project});
      },
    );

    test('missing', () async {
      expect(
        await call({'operation': 'get-brief'}),
        'Error: project_dir is required',
      );
    });

    test('not registered', () async {
      expect(
        await call({'operation': 'get-brief', 'project_dir': '/nope'}),
        'Error: project_dir must be one of: $project',
      );
      expect(
        await call({
          'operation': 'get-brief',
          'project_dir': '/other/.worktrees/x',
        }),
        'Error: project_dir must be one of: $project This is a git worktree '
        "path: pass the main checkout's project_dir.",
      );
      expect(fake.requests, isEmpty);
    });
  });

  group('arguments', () {
    test('an unknown argument names the recognized ones', () async {
      expect(
        await callOp('get-document', {'id': 'G-02'}),
        'Error: Unknown argument(s) for get-document: id. '
        'Recognized arguments: document, operation, project_dir',
      );
      expect(
        await call({'operation': 'list-projects', 'limit': 3}),
        startsWith('Error: Unknown argument(s) for list-projects: limit.'),
      );
      expect(fake.requests, isEmpty);
    });

    test('null values count as absent', () async {
      fake.answer('GET', '/ext/v1/projects/-/brief', FakeAnswer.text('b'));
      expect(await callOp('get-brief', {'document': null}), endsWith('b'));
    });

    test('an unknown or missing operation', () async {
      expect(
        await call({'operation': 'get-review', 'project_dir': project}),
        startsWith('Error: Invalid operation. Must be one of: get-brief,'),
      );
      expect(await call({}), 'Error: operation is required');
    });

    test('required arguments', () async {
      expect(await callOp('get-document'), 'Error: document is required');
      expect(await callOp('get-target'), 'Error: target is required');
      expect(await callOp('message-status'), 'Error: message is required');
      expect(
        await callOp('send-message', {'category': 'gap', 'subject': 's'}),
        'Error: body is required',
      );
      expect(
        await callOp('send-message', {
          'category': 'rant',
          'subject': 's',
          'body': 'b',
        }),
        'Error: Invalid category. Must be one of: question, conflict, gap, '
        'correction, proposal',
      );
      expect(fake.requests, isEmpty);
    });

    test('unconfigured: every operation but list-projects', () async {
      final bare = ArchitectConfig.parse(
        ['--project-dir=$project'],
        env: {'HOME': tmp.path},
      );
      for (final op in architectOperations.where((o) => o != 'list-projects')) {
        final text = _text(
          await dispatchArchitect(
            {'operation': op, 'project_dir': project},
            client,
            bare,
          ),
        );
        expect(text, architectNotConfigured, reason: op);
      }
      expect(
        architectNotConfigured,
        'Error: architect is not configured (set ARCHITECT_SERVER_URL and '
        'ARCHITECT_SERVER_TOKEN).',
      );
      expect(fake.requests, isEmpty);
    });
  });

  test('the tool lists exactly the nine operations', () {
    expect(architectOperations, hasLength(9));
    expect(architectAllowedArgsByOperation.keys.toSet(), {
      ...architectOperations,
    });
    expect(architectToolDescription, startsWith('Read what Architect holds'));
    expect(
      architectToolDescription,
      endsWith('Say what you saw and where. Do not send progress reports.'),
    );
  });
}
