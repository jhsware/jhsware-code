import 'package:jhsware_code_fetch/fetch_mcp.dart';
import 'package:test/test.dart';

import 'fake_servers.dart';

void main() {
  group('isGithubBrokerUrl', () {
    const cases = {
      'https://github.com/o/r/blob/main/README.md': true,
      'https://www.github.com/o/r': true,
      'https://raw.githubusercontent.com/o/r/main/README.md': true,
      'https://api.github.com/repos/o/r/contents/README.md': true,
      'https://GitHub.COM/o/r': true,
      'https://github.com:443/o/r': true,
      'http://github.com/a/b': false,
      'https://github.com:8443/a/b': false,
      'https://api.github.com@evil.example/x': false,
      'https://user@github.com/a/b': false,
      'https://github.com.evil.example/a/b': false,
      'https://evilgithub.com/a/b': false,
      'https://gist.github.com/x': false,
      'https://github.com./a/b': false,
      'ftp://github.com/a': false,
      'https://example.com/a': false,
    };
    for (final MapEntry(key: url, value: expected) in cases.entries) {
      test('$url -> $expected', () {
        expect(isGithubBrokerUrl(Uri.parse(url)), expected);
      });
    }
  });

  group('GithubBrokerClient.fromEnvironment', () {
    test('missing variable -> null', () {
      expect(GithubBrokerClient.fromEnvironment({}), isNull);
    });

    test('empty variable -> null', () {
      expect(
        GithubBrokerClient.fromEnvironment({kGithubBrokerSockEnv: ''}),
        isNull,
      );
    });

    test('set variable -> client for that socket', () {
      final client = GithubBrokerClient.fromEnvironment({
        kGithubBrokerSockEnv: '/run/broker.sock',
      });
      expect(client, isNotNull);
      expect(client!.socketPath, '/run/broker.sock');
      expect(client.toString(), isNot(contains('/run/broker.sock')));
    });
  });

  group('GithubBrokerClient.fetch', () {
    late FakeBroker broker;
    late GithubBrokerClient client;
    late CapturedStderr stderrCapture;
    const url = 'https://github.com/o/r/blob/main/README.md';

    setUp(() async {
      broker = await FakeBroker.start();
      client = GithubBrokerClient(
        broker.socketPath,
        timeout: const Duration(milliseconds: 500),
      );
      stderrCapture = CapturedStderr();
    });

    tearDown(() async {
      client.close();
      await broker.close();
      // No log line ever holds the socket path.
      expect(stderrCapture.text, isNot(contains(broker.socketPath)));
    });

    Future<GithubBrokerAnswer> fetch([GithubBrokerClient? other]) =>
        withCapturedStderr(stderrCapture, () => (other ?? client).fetch(url));

    test('sends POST /v1/fetch with the URL as JSON', () async {
      broker.answerJson({'handled': false, 'reason': 'not_github'});
      await fetch();
      expect(broker.requests, hasLength(1));
      final request = broker.requests.single;
      expect(request.method, 'POST');
      expect(request.path, '/v1/fetch');
      expect(request.contentType, 'application/json');
      expect(request.json, {'url': url});
    });

    test('handled: false -> GithubBrokerNotHandled', () async {
      broker.answerJson({'handled': false, 'reason': 'no_token'});
      final answer = await fetch();
      expect(answer, isA<GithubBrokerNotHandled>());
      expect((answer as GithubBrokerNotHandled).reason, 'no_token');
    });

    test('handled: true with content -> GithubBrokerContent', () async {
      broker.answerJson({
        'handled': true,
        'status': 200,
        'content_type': 'text/plain; charset=utf-8',
        'body': '# Private readme',
        'truncated': false,
        'resolved': 'api.github.com/repos/o/r/contents/README.md?ref=main',
      });
      final answer = await fetch();
      expect(answer, isA<GithubBrokerContent>());
      final content = answer as GithubBrokerContent;
      expect(content.status, 200);
      expect(content.contentType, 'text/plain; charset=utf-8');
      expect(content.body, '# Private readme');
      expect(content.truncated, isFalse);
      expect(
        content.resolved,
        'api.github.com/repos/o/r/contents/README.md?ref=main',
      );
    });

    test('handled: true with error -> GithubBrokerError', () async {
      broker.answerJson({
        'handled': true,
        'error': 'unsupported_url',
        'message': 'This GitHub URL cannot be read with a token.',
      });
      final answer = await fetch();
      expect(answer, isA<GithubBrokerError>());
      final error = answer as GithubBrokerError;
      expect(error.code, 'unsupported_url');
      expect(error.message, 'This GitHub URL cannot be read with a token.');
    });

    test('error message is cut to 300 characters', () async {
      broker.answerJson({
        'handled': true,
        'error': 'upstream_failed',
        'message': 'x' * 1000,
      });
      final answer = await fetch() as GithubBrokerError;
      expect(answer.message, hasLength(300));
    });

    test('an error wins over content in the same answer', () async {
      broker.answerJson({
        'handled': true,
        'error': 'token_gone',
        'message': 'gone',
        'status': 200,
        'body': 'secret page',
      });
      expect(await fetch(), isA<GithubBrokerError>());
    });

    test('status 500 -> unavailable', () async {
      broker.answerRaw(500, '{"handled": true, "status": 200, "body": "x"}');
      final answer = await fetch();
      expect(answer, isA<GithubBrokerUnavailable>());
      expect((answer as GithubBrokerUnavailable).kind, 'status 500');
      expect(stderrCapture.text, contains('GitHub broker unavailable'));
      expect(stderrCapture.text, isNot(contains('"body"')));
    });

    test('invalid JSON -> unavailable', () async {
      broker.answerRaw(200, 'not json');
      final answer = await fetch();
      expect((answer as GithubBrokerUnavailable).kind, 'invalid answer');
    });

    test('a JSON value that is not an object -> unavailable', () async {
      broker.answerRaw(200, '[1, 2]');
      expect(await fetch(), isA<GithubBrokerUnavailable>());
    });

    test('handled missing -> unavailable', () async {
      broker.answerJson({'status': 200, 'body': 'x'});
      expect(await fetch(), isA<GithubBrokerUnavailable>());
    });

    test('handled: true without content or error -> unavailable', () async {
      broker.answerJson({'handled': true, 'status': '200', 'body': 'x'});
      expect(await fetch(), isA<GithubBrokerUnavailable>());
    });

    test('a socket that does not exist -> unavailable', () async {
      final missing = GithubBrokerClient(broker.missingSocketPath);
      final answer = await fetch(missing);
      missing.close();
      expect((answer as GithubBrokerUnavailable).kind, 'connection failed');
      expect(stderrCapture.text, isNot(contains(broker.missingSocketPath)));
    });

    test('a broker that never answers -> unavailable after timeout', () async {
      broker.neverAnswer();
      final answer = await fetch();
      expect((answer as GithubBrokerUnavailable).kind, 'timeout');
      expect(
        stderrCapture.text,
        contains('GitHub broker unavailable: timeout'),
      );
    });

    test('the client can be used for several requests', () async {
      broker.answerJson({'handled': false, 'reason': 'not_github'});
      broker.answerJson({'handled': false, 'reason': 'no_token'});
      expect(await fetch(), isA<GithubBrokerNotHandled>());
      expect(await fetch(), isA<GithubBrokerNotHandled>());
      expect(broker.requests, hasLength(2));
    });
  });
}
