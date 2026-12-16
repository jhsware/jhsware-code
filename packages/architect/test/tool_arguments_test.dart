import 'dart:io';

import 'package:jhsware_code_architect/architect_mcp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'fake_architect.dart';

/// dispatchArchitect's checks before any request: project_dir and its
/// worktree aliases, unknown and missing arguments, and the unconfigured
/// answer (external-architect-mcp §3, §5).
void main() {
  late ToolFixture f;
  late String project;
  late FakeArchitect fake;
  late ArchitectApiClient client;

  setUp(() async {
    f = await ToolFixture.start('architect_args_');
    (project, fake, client) = (f.project, f.fake, f.client);
  });

  tearDown(() => f.close());

  Future<String> call(Map<String, dynamic> args) => f.call(args);

  Future<String> callOp(String op, [Map<String, dynamic>? more]) =>
      f.callOp(op, more);

  RecordedRequest only() => f.only();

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
        f.config = f.parseConfig([
          '--project-dir=$worktree',
          '--server-url=${fake.url}',
          '--token=tok',
        ]);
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

    test('draft-document: kind, title and body are required, kind is '
        'guideline or pattern, and nothing else is taken', () async {
      final ok = {'kind': 'pattern', 'title': 'Retry', 'body': 'Do it.'};
      for (final (more, error) in [
        ({...ok}..remove('kind'), 'Error: kind is required'),
        ({...ok, 'kind': '  '}, 'Error: kind is required'),
        ({...ok}..remove('title'), 'Error: title is required'),
        ({...ok, 'title': ''}, 'Error: title is required'),
        ({...ok}..remove('body'), 'Error: body is required'),
        ({...ok, 'body': ' \n '}, 'Error: body is required'),
        (
          {...ok, 'kind': 'rule'},
          'Error: Invalid kind. Must be one of: guideline, pattern',
        ),
      ]) {
        expect(await callOp('draft-document', more), error, reason: '$more');
      }
      expect(
        await callOp('draft-document', {...ok, 'refs': 'G-01'}),
        'Error: Unknown argument(s) for draft-document: refs. Recognized '
        'arguments: body, fws, kind, langs, operation, project_dir, summary, '
        'title',
      );
      expect(fake.requests, isEmpty);
    });

    test('unconfigured: every operation but list-projects', () async {
      final bare = f.parseConfig(['--project-dir=$project']);
      for (final op in architectOperations.where((o) => o != 'list-projects')) {
        final text = textOf(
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

  test('the tool lists exactly the ten operations', () {
    expect(architectOperations, hasLength(10));
    expect(architectOperations, contains('draft-document'));
    expect(architectAllowedArgsByOperation.keys.toSet(), {
      ...architectOperations,
    });
    expect(architectToolDescription, startsWith('Read what Architect holds'));
    expect(architectToolDescription, isNot(contains('Read-only')));
    expect(
      architectToolDescription,
      contains('Say what you saw and where. Do not send progress reports.'),
    );
    expect(
      architectToolDescription,
      endsWith('get-document does not serve it until a person has.'),
    );
  });
}
