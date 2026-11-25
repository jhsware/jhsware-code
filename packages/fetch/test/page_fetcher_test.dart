import 'package:jhsware_code_fetch/fetch_mcp.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:test/test.dart';

import 'fake_servers.dart';

const githubUrl = 'https://github.com/o/r/blob/main/README.md';
const githubPath = '/o/r/blob/main/README.md';

Map<String, Object?> brokerContent(
  String body, {
  int status = 200,
  String contentType = 'text/plain; charset=utf-8',
}) => {
  'handled': true,
  'status': status,
  'content_type': contentType,
  'body': body,
  'truncated': false,
  'resolved': 'api.github.com/repos/o/r/contents/README.md?ref=main',
};

String resultText(CallToolResult r) => (r.content.first as TextContent).text;

void main() {
  late FakeBroker broker;
  late FakeWebServer web;
  late GithubBrokerClient client;
  late CapturedStderr stderrCapture;
  // URLs given to the robots check and the direct fetch of fetchPage.
  late List<String> robotsChecks;
  late List<Uri> directFetches;
  final httpConfig = HttpClientConfig(
    maxRetries: 1,
    timeout: const Duration(seconds: 5),
  );

  setUp(() async {
    broker = await FakeBroker.start();
    web = await FakeWebServer.start();
    client = GithubBrokerClient(broker.socketPath);
    stderrCapture = CapturedStderr();
    robotsChecks = [];
    directFetches = [];
  });

  tearDown(() async {
    client.close();
    await broker.close();
    await web.close();
    expect(stderrCapture.text, isNot(contains(broker.socketPath)));
  });

  /// Robots check that records the URL and allows it.
  Future<String?> recordRobots(String url, HttpClientConfig _) async {
    robotsChecks.add(url);
    return null;
  }

  /// Direct fetch that records the URL and sends it to the fake web server.
  Future<HttpFetchResult> fetchFromFakeWeb(
    Uri uri, {
    HttpClientConfig? config,
    RetryLogger? onRetry,
  }) {
    directFetches.add(uri);
    return fetchUrlWithRetry(
      uri.replace(scheme: 'http', host: '127.0.0.1', port: web.port),
      config: config,
      onRetry: onRetry,
    );
  }

  Future<PageFetchOutcome> fetch(
    String url, {
    GithubBrokerClient? brokerClient,
    bool useBroker = true,
  }) => withCapturedStderr(
    stderrCapture,
    () => fetchPage(
      url,
      httpConfig: httpConfig,
      checkRobots: true,
      broker: useBroker ? (brokerClient ?? client) : null,
      directFetch: fetchFromFakeWeb,
      robotsCheck: recordRobots,
    ),
  );

  PageFetched expectFetched(PageFetchOutcome outcome) {
    expect(outcome, isA<PageFetched>());
    return outcome as PageFetched;
  }

  String expectRefused(PageFetchOutcome outcome) {
    expect(outcome, isA<PageFetchRefused>());
    final message = (outcome as PageFetchRefused).message;
    expect(message, isNot(contains(broker.socketPath)));
    return message;
  }

  group('GitHub URL with broker content', () {
    test('2xx -> the content of the broker, no other request', () async {
      broker.answerJson(brokerContent('# Private readme'));
      final page = expectFetched(await fetch(githubUrl));
      expect(page.viaBroker, isTrue);
      expect(page.result.statusCode, 200);
      expect(page.result.body, '# Private readme');
      expect(page.result.contentType, 'text/plain; charset=utf-8');
      expect(broker.requests.single.json, {'url': githubUrl});
      expect(robotsChecks, isEmpty);
      expect(directFetches, isEmpty);
      expect(web.requests, isEmpty);
    });

    test('403 -> refused with the token note, no direct fetch', () async {
      broker.answerJson(brokerContent('{"message":"denied"}', status: 403));
      final message = expectRefused(await fetch(githubUrl));
      expect(message, startsWith('Error: Access forbidden (403).'));
      expect(message, endsWith(kTokenRefusedNote));
      expect(message, isNot(contains('denied')));
      expect(directFetches, isEmpty);
      expect(robotsChecks, isEmpty);
    });

    test('401 -> refused with the token note', () async {
      broker.answerJson(brokerContent('', status: 401));
      final message = expectRefused(await fetch(githubUrl));
      expect(message, startsWith('Error: Authentication required (401).'));
      expect(message, endsWith(kTokenRefusedNote));
    });

    test('404 -> refused without a note, no direct fetch', () async {
      broker.answerJson(brokerContent('', status: 404));
      final message = expectRefused(await fetch(githubUrl));
      expect(
        message,
        'Error: Page not found (404). '
        'The requested URL may no longer exist.',
      );
      expect(directFetches, isEmpty);
    });

    test('500 -> refused as a server error', () async {
      broker.answerJson(brokerContent('', status: 502));
      final message = expectRefused(await fetch(githubUrl));
      expect(message, startsWith('Error: Server error (status 502).'));
      expect(directFetches, isEmpty);
    });

    test('429 -> refused as rate limited', () async {
      broker.answerJson(brokerContent('', status: 429));
      final message = expectRefused(await fetch(githubUrl));
      expect(message, startsWith('Error: Rate limited (429).'));
    });
  });

  test('broker error -> refused with the code, no direct fetch', () async {
    broker.answerJson({
      'handled': true,
      'error': 'secrets_locked',
      'message': 'The secrets of the host are locked.',
    });
    final message = expectRefused(await fetch(githubUrl));
    expect(
      message,
      'Error: GitHub access through the host failed (secrets_locked): '
      'The secrets of the host are locked.',
    );
    expect(directFetches, isEmpty);
    expect(robotsChecks, isEmpty);
    expect(web.requests, isEmpty);
  });

  group('direct fetch', () {
    test('handled: false -> robots check and direct fetch', () async {
      broker.answerJson({'handled': false, 'reason': 'no_token'});
      web.page(githubPath, 'public readme', contentType: 'text/plain');
      final page = expectFetched(await fetch(githubUrl));
      expect(page.viaBroker, isFalse);
      expect(page.result.body, 'public readme');
      expect(broker.requests, hasLength(1));
      expect(robotsChecks, [githubUrl]);
      expect(directFetches, [Uri.parse(githubUrl)]);
      expect(web.requests, [githubPath]);
    });

    test('handled: false and 404 -> no credentials note', () async {
      broker.answerJson({'handled': false, 'reason': 'no_token'});
      final message = expectRefused(await fetch(githubUrl));
      expect(message, startsWith('Error: Page not found (404).'));
      expect(message, isNot(contains(kBrokerUnavailableNote)));
    });

    test('broker answers 500 and direct 404 -> credentials note', () async {
      broker.answerRaw(500, 'internal error at /run/secret.sock');
      final message = expectRefused(await fetch(githubUrl));
      expect(message, startsWith('Error: Page not found (404).'));
      expect(message, endsWith(kBrokerUnavailableNote));
      expect(message, isNot(contains('/run/secret.sock')));
      expect(directFetches, hasLength(1));
    });

    test('broker socket missing and direct 403 -> credentials note', () async {
      final missing = GithubBrokerClient(broker.missingSocketPath);
      web.page(githubPath, 'nope', status: 403);
      final message = expectRefused(
        await fetch(githubUrl, brokerClient: missing),
      );
      missing.close();
      expect(message, startsWith('Error: Access forbidden (403).'));
      expect(message, endsWith(kBrokerUnavailableNote));
      expect(message, isNot(contains(broker.missingSocketPath)));
      expect(stderrCapture.text, isNot(contains(broker.missingSocketPath)));
    });

    test('broker unavailable and direct 2xx -> the page', () async {
      broker.answerRaw(200, 'not json');
      web.page(githubPath, 'public readme');
      final page = expectFetched(await fetch(githubUrl));
      expect(page.viaBroker, isFalse);
      expect(page.result.body, 'public readme');
    });

    test('without a broker a GitHub URL is fetched directly', () async {
      web.page(githubPath, 'public readme');
      final page = expectFetched(await fetch(githubUrl, useBroker: false));
      expect(page.result.body, 'public readme');
      expect(broker.requests, isEmpty);
    });

    test('without a broker a 404 has no credentials note', () async {
      final message = expectRefused(await fetch(githubUrl, useBroker: false));
      expect(
        message,
        'Error: Page not found (404). The requested URL may no longer exist.',
      );
    });
  });

  group('URLs that never go to the broker', () {
    for (final url in [
      'http://github.com/a/b',
      'https://github.com:8443/a/b',
      'https://github.com.evil.example/a/b',
      'https://evilgithub.com/a/b',
      'https://api.github.com@evil.example/x',
      'https://gist.github.com/x',
    ]) {
      test(url, () async {
        await fetch(url);
        expect(broker.requests, isEmpty);
        expect(directFetches, [Uri.parse(url)]);
      });
    }

    test('a page of another host, with the real fetch functions', () async {
      web.page('/page', '<html><body>hello</body></html>');
      final url = '${web.origin}/page';
      final page = expectFetched(
        await withCapturedStderr(
          stderrCapture,
          () => fetchPage(
            url,
            httpConfig: httpConfig,
            checkRobots: true,
            broker: client,
          ),
        ),
      );
      expect(page.viaBroker, isFalse);
      expect(page.result.body, contains('hello'));
      expect(broker.requests, isEmpty);
      // robots.txt is read on the port of the page; none there allows it.
      expect(web.requests, ['/robots.txt', '/page']);
    });
  });

  group('refused schemes', () {
    for (final url in [
      'ftp://x',
      'file:///etc/passwd',
      'x',
      'github.com/o/r',
    ]) {
      test(url, () async {
        final message = expectRefused(await fetch(url));
        expect(message, 'Error: Invalid URL scheme. Must be http or https.');
        expect(broker.requests, isEmpty);
        expect(robotsChecks, isEmpty);
        expect(directFetches, isEmpty);
        expect(web.requests, isEmpty);
      });
    }

    test('an invalid URL', () async {
      final message = expectRefused(await fetch('http://[::1'));
      expect(message, startsWith('Error: Invalid URL: '));
      expect(directFetches, isEmpty);
    });
  });

  group('fetch-and-transform URL operations', () {
    Future<String> convert(Map<String, dynamic> args) async => resultText(
      await withCapturedStderr(
        stderrCapture,
        () => handleConvert(args, httpConfig, broker: client),
      ),
    );

    test('fetch-to-markdown reads a GitHub URL through the broker', () async {
      broker.answerJson(
        brokerContent(
          '<html><body><p>Private <b>text</b></p></body></html>',
          contentType: 'text/html',
        ),
      );
      final text = await convert({
        'operation': 'fetch-to-markdown',
        'url': githubUrl,
      });
      expect(text, '# Content from $githubUrl\n\nPrivate **text**');
      expect(broker.requests.single.json, {'url': githubUrl});
    });

    test('html-to-links reads a GitHub URL through the broker', () async {
      broker.answerJson(
        brokerContent(
          '<html><body><a href="/o/r/issues">Issues</a></body></html>',
          contentType: 'text/html',
        ),
      );
      final text = await convert({
        'operation': 'html-to-links',
        'url': githubUrl,
      });
      expect(text, contains('- Issues: https://github.com/o/r/issues'));
    });

    test('a broker error is shown and nothing else is fetched', () async {
      broker.answerJson({
        'handled': true,
        'error': 'unsupported_url',
        'message': 'This GitHub URL cannot be read with a token.',
      });
      final text = await convert({
        'operation': 'fetch-to-markdown',
        'url': 'https://github.com/o/r/settings',
      });
      expect(text, startsWith('Error: GitHub access through the host failed'));
      expect(text, contains('(unsupported_url)'));
    });

    for (final operation in ['fetch-to-markdown', 'html-to-links']) {
      test('$operation refuses a file URL', () async {
        final text = await convert({
          'operation': operation,
          'url': 'file:///etc/passwd',
        });
        expect(text, 'Error: Invalid URL scheme. Must be http or https.');
        expect(broker.requests, isEmpty);
      });
    }
  });
}
