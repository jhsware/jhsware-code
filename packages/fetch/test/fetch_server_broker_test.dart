@Timeout(Duration(minutes: 2))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:jhsware_code_fetch/fetch_mcp.dart';
import 'package:jhsware_code_shared_libs/testing.dart';
import 'package:test/test.dart';

import 'fake_servers.dart';

const githubUrl = 'https://github.com/o/r/blob/main/README.md';

/// Hands the server process to [McpStdioTestClient] without its stderr,
/// which this test reads itself.
class _WithoutStderr implements Process {
  _WithoutStderr(this._inner);

  final Process _inner;

  @override
  Stream<List<int>> get stdout => _inner.stdout;

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  IOSink get stdin => _inner.stdin;

  @override
  Future<int> get exitCode => _inner.exitCode;

  @override
  int get pid => _inner.pid;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) =>
      _inner.kill(signal);
}

/// End-to-end: the fetch server started with GITHUB_BROKER_SOCK reads
/// GitHub URLs through the fake broker. Every call queues a broker answer
/// first, so no GitHub request leaves the machine.
void main() {
  late FakeBroker broker;
  late Process server;
  late McpStdioTestClient client;
  final serverStderr = StringBuffer();

  setUpAll(() async {
    broker = await FakeBroker.start();
    server = await Process.start(
      Platform.resolvedExecutable,
      ['bin/fetch_mcp.dart'],
      environment: {kGithubBrokerSockEnv: broker.socketPath},
    );
    server.stderr.transform(utf8.decoder).listen(serverStderr.write);
    client = McpStdioTestClient(_WithoutStderr(server));
    await client.initialize(clientName: 'fetch-broker-test');
  });

  tearDownAll(() async {
    server.kill();
    await server.exitCode;
    await broker.close();
    expect(serverStderr.toString(), isNot(contains(broker.socketPath)));
  });

  void answerContent(String body, {String contentType = 'text/plain'}) =>
      broker.answerJson({
        'handled': true,
        'status': 200,
        'content_type': contentType,
        'body': body,
        'truncated': false,
        'resolved': 'api.github.com/repos/o/r/contents/README.md?ref=main',
      });

  test('startup log shows githubBroker=on and not the socket path', () async {
    for (var i = 0; i < 40; i++) {
      if (serverStderr.toString().contains('githubBroker=')) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(serverStderr.toString(), contains('githubBroker=on'));
    expect(serverStderr.toString(), isNot(contains(broker.socketPath)));
  });

  test(
    'fetch returns text of the broker without the content type prefix',
    () async {
      answerContent('# Private readme\n\nline 2');
      final text = await client.callTool('fetch', {'url': githubUrl});
      expect(text, 'Contents of $githubUrl:\n# Private readme\n\nline 2');
      expect(broker.requests.last.json, {'url': githubUrl});
    },
  );

  test('fetch simplifies HTML of the broker', () async {
    answerContent(
      '<html><body><main>Private page</main></body></html>',
      contentType: 'text/html; charset=utf-8',
    );
    final text = await client.callTool('fetch', {'url': githubUrl});
    expect(text, 'Contents of $githubUrl:\nPrivate page');
  });

  test('fetch-links extracts links from HTML of the broker', () async {
    answerContent(
      '<html><body><a href="/o/r/issues">Issues</a></body></html>',
      contentType: 'text/html',
    );
    final text = await client.callTool('fetch-links', {'url': githubUrl});
    expect(text, 'Links of $githubUrl:\nIssues: https://github.com/o/r/issues');
  });

  test('fetch-and-transform fetch-to-markdown uses the broker', () async {
    answerContent('<html><body><p>Private</p></body></html>');
    final text = await client.callTool('fetch-and-transform', {
      'operation': 'fetch-to-markdown',
      'url': githubUrl,
    });
    expect(text, '# Content from $githubUrl\n\nPrivate');
  });

  test('fetch-and-transform html-to-links uses the broker', () async {
    answerContent('<html><body><a href="/o/r/pulls">Pulls</a></body></html>');
    final text = await client.callTool('fetch-and-transform', {
      'operation': 'html-to-links',
      'url': githubUrl,
    });
    expect(text, contains('- Pulls: https://github.com/o/r/pulls'));
  });

  test('a broker error is shown to the model', () async {
    broker.answerJson({
      'handled': true,
      'error': 'secrets_locked',
      'message': 'The secrets of the host are locked.',
    });
    final text = await client.callTool('fetch', {'url': githubUrl});
    expect(
      text,
      'Error: GitHub access through the host failed (secrets_locked): '
      'The secrets of the host are locked.',
    );
  });

  test('fetch refuses a scheme other than http or https', () async {
    final before = broker.requests.length;
    final text = await client.callTool('fetch', {'url': 'file:///etc/passwd'});
    expect(text, 'Error: Invalid URL scheme. Must be http or https.');
    expect(broker.requests, hasLength(before));
  });
}
