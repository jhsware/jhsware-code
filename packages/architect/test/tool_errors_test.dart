import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:jhsware_code_architect/architect_mcp.dart';
import 'package:test/test.dart';

import 'fake_architect.dart';

/// The error lines of external-architect-mcp §5, connection failures and
/// retries, against the in-process fake architect_server.
void main() {
  late ToolFixture f;
  late String project;
  late FakeArchitect fake;

  setUp(() async {
    f = await ToolFixture.start('architect_errors_');
    (project, fake) = (f.project, f.fake);
  });

  tearDown(() => f.close());

  Future<String> callOp(String op, [Map<String, dynamic>? more]) =>
      f.callOp(op, more);

  const message = {'category': 'gap', 'subject': 's', 'body': 'b'};

  group('server errors', () {
    test('404: the project is not on the map', () async {
      fake.answer(
        'GET',
        '/ext/v1/projects/-/brief',
        FakeAnswer.error(
          404,
          'NOT_FOUND',
          '$project is not known to Architect. It may not have been '
              'ingested from Planner yet.',
        ),
      );
      expect(
        await callOp('get-brief'),
        'Error: $project is not known to Architect. It may not have been '
        'ingested from Planner yet.',
      );
    });

    test('409: more than one project matches', () async {
      fake.answer(
        'GET',
        '/ext/v1/projects/-/targets',
        FakeAnswer.json({
          'error': {
            'code': 'CONFLICT',
            'message':
                '$project matches two projects: legacy_api, orders_api. '
                'Name one with project=<id>.',
            'candidates': ['legacy_api', 'orders_api'],
          },
        }, status: 409),
      );
      expect(
        await callOp('list-targets'),
        'Error: $project matches two projects: legacy_api, orders_api. '
        'Name one with project=<id>.',
      );
    });

    test('404: a document that is not published, or not known', () async {
      fake.answer(
        'GET',
        '/ext/v1/documents/G-09',
        FakeAnswer.error(404, 'NOT_FOUND', 'G-09 is not published.'),
      );
      expect(
        await callOp('get-document', {'document': 'G-09'}),
        'Error: G-09 is not published.',
      );
      fake.answer(
        'GET',
        '/ext/v1/targets/T-09',
        FakeAnswer.error(404, 'NOT_FOUND', 'T-09 is not known.'),
      );
      expect(
        await callOp('get-target', {'target': 'T-09'}),
        'Error: T-09 is not known.',
      );
    });

    test('400: a ref code that is not known', () async {
      fake.answer(
        'POST',
        '/ext/v1/messages',
        FakeAnswer.error(400, 'VALIDATION_ERROR', 'G-99 is not known.'),
      );
      expect(
        await callOp('send-message', {
          ...message,
          'refs': ['G-99'],
        }),
        'Error: G-99 is not known. Send the message without it, or with the '
        'right code.',
      );
      fake.answer(
        'POST',
        '/ext/v1/messages',
        FakeAnswer.error(400, 'VALIDATION_ERROR', 'G-98, T-97 are not known'),
      );
      expect(
        await callOp('send-message', message),
        'Error: G-98, T-97 are not known. Send the message without them, or '
        'with the right code.',
      );
    });

    test('400: a server message that already says what to do is kept', () {
      expect(
        architectErrorLine(
          ArchitectHttpException(
            400,
            message: 'G-99 is not known. Send the message without it.',
            envelope: true,
          ),
          operation: 'send-message',
          serverUrl: 'x',
        ),
        'Error: G-99 is not known. Send the message without it.',
      );
    });

    test('429: too many messages', () async {
      fake.answer(
        'POST',
        '/ext/v1/messages',
        FakeAnswer.error(429, 'RATE_LIMITED', 'twenty per hour'),
      );
      expect(
        await callOp('send-message', message),
        'Error: too many messages from this agent in the last hour. '
        'Try again later.',
      );
    });

    test('413: the server message', () async {
      fake.answer(
        'POST',
        '/ext/v1/messages',
        FakeAnswer.error(413, 'TOO_LARGE', 'The body is over 8 KiB.'),
      );
      expect(
        await callOp('send-message', message),
        'Error: The body is over 8 KiB.',
      );
    });

    test('422: a credential in the message', () async {
      fake.answer(
        'POST',
        '/ext/v1/messages',
        FakeAnswer.error(422, 'SECRET_DETECTED', 'looks like an AWS key'),
      );
      expect(
        await callOp('send-message', message),
        'Error: the message looks like it contains a credential. '
        'Remove it and send again.',
      );
    });

    test('401: the token is not accepted', () async {
      fake.answer(
        'GET',
        '/ext/v1/projects/-/brief',
        FakeAnswer.error(401, 'UNAUTHORIZED', 'token revoked'),
      );
      expect(
        await callOp('get-brief'),
        'Error: Architect did not accept the token.',
      );
    });

    test('404 "No such route:": the tool is too old', () async {
      // Nothing set up: the fake answers as the router does.
      expect(
        await callOp('message-status', {'message': 'M-001'}),
        'Error: this architect tool is too old for the Architect server. '
        'Update the jhsware-code plugin.',
      );
    });

    test('404 without an envelope: the tool is too old', () async {
      fake.answer(
        'GET',
        '/ext/v1/projects/-/brief',
        FakeAnswer.text('Not Found', status: 404),
      );
      expect(await callOp('get-brief'), architectTooOld);
    });

    test('another status without a message', () async {
      fake.answer(
        'GET',
        '/ext/v1/projects/-/brief',
        FakeAnswer.text('', status: 500),
      );
      expect(await callOp('get-brief'), 'Error: Architect answered HTTP 500.');
    });
  });

  group('connection', () {
    test('connection refused: not reachable', () async {
      final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final url = 'http://127.0.0.1:${closed.port}';
      await closed.close(force: true);
      final down = ArchitectApiClient(baseUrl: url, client: http.Client());
      addTearDown(down.close);
      final downConfig = f.parseConfig([
        '--project-dir=$project',
        '--server-url=$url',
        '--token=tok',
      ]);
      final text = textOf(
        await dispatchArchitect(
          {'operation': 'get-brief', 'project_dir': project},
          down,
          downConfig,
        ),
      );
      expect(text, 'Error: Architect is not reachable at $url.');
    });

    test('a read is retried once after a dropped connection', () async {
      fake.answer('GET', '/ext/v1/projects/-/brief', FakeAnswer.text('b'));
      fake.drops = 1;
      expect(await callOp('get-brief'), 'Project dir: $project\n\nb');
      expect(fake.requests, hasLength(2));
    });

    test('a read gives up after two attempts', () async {
      fake.drops = 5;
      expect(
        await callOp('get-document', {'document': 'G-01'}),
        'Error: Architect is not reachable at ${fake.url}.',
      );
      expect(fake.requests, hasLength(2));
    });

    test('send-message is not retried', () async {
      fake.answer(
        'POST',
        '/ext/v1/messages',
        FakeAnswer.json({'id': 'u', 'code': 'M-1'}, status: 201),
      );
      fake.drops = 1;
      expect(
        await callOp('send-message', message),
        'Error: Architect is not reachable at ${fake.url}.',
      );
      expect(fake.requests, hasLength(1));
    });

    test('no answer within the timeout counts as a connection error', () async {
      final slow = ArchitectApiClient(
        baseUrl: fake.url,
        client: http.Client(),
        token: 'tok',
        timeout: const Duration(milliseconds: 200),
      );
      addTearDown(slow.close);
      fake.answer('GET', '/ext/v1/projects/-/brief', FakeAnswer.text('b'));
      fake.delay = const Duration(seconds: 1);
      final text = textOf(
        await dispatchArchitect(
          {'operation': 'get-brief', 'project_dir': project},
          slow,
          f.config,
        ),
      );
      expect(text, 'Error: Architect is not reachable at ${fake.url}.');
      expect(fake.requests, hasLength(2));
    });

    test('a TLS failure says to check the CA', () {
      expect(
        architectErrorLine(
          ArchitectUnreachableException(
            const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
            tls: true,
          ),
          operation: 'get-brief',
          serverUrl: 'https://localhost:9470',
        ),
        'Error: Architect is not reachable at https://localhost:9470. Its TLS '
        'certificate was not accepted: check --ca-cert '
        '(ARCHITECT_SERVER_CA_CERT).',
      );
    });
  });

  group('draft-document', () {
    const draft = {'kind': 'pattern', 'title': 't', 'body': 'b'};

    Future<String> refused(int status, String code, String message) {
      fake.answer(
        'POST',
        '/ext/v1/documents',
        FakeAnswer.error(status, code, message),
      );
      return callOp('draft-document', draft);
    }

    test('422, 429 and 413 have their own lines', () async {
      expect(
        await refused(422, 'SECRET_DETECTED', 'Found an AWS key in body'),
        'Error: the draft looks like it contains a credential. '
        'Remove it and send again.',
      );
      expect(
        await refused(429, 'RATE_LIMITED', 'too many drafts'),
        'Error: too many drafts from this agent in the last hour. '
        'Try again later.',
      );
      expect(
        await refused(413, 'TOO_LARGE', 'body is 70000 bytes'),
        'Error: the draft is too large (at most 64 KiB).',
      );
    });

    test('400 and 409 pass the server message on', () async {
      expect(
        await refused(400, 'VALIDATION_ERROR', 'summary must be a single line'),
        'Error: summary must be a single line',
      );
      expect(
        await refused(409, 'CONFLICT', '$project matches two projects: a, b.'),
        'Error: $project matches two projects: a, b.',
      );
    });

    test('404 "No such route:": the server has no draft route yet', () async {
      // Nothing set up: the fake answers as the router does.
      expect(await callOp('draft-document', draft), architectTooOld);
    });

    test('is not retried after a dropped connection', () async {
      fake.answer(
        'POST',
        '/ext/v1/documents',
        FakeAnswer.json({'id': 'd', 'letter': 'A'}, status: 201),
      );
      fake.drops = 1;
      expect(
        await callOp('draft-document', draft),
        'Error: Architect is not reachable at ${fake.url}.',
      );
      expect(fake.requests, hasLength(1));
    });
  });
}
