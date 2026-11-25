import 'package:jhsware_code_fetch/fetch_mcp.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:test/test.dart';

import 'fake_servers.dart';

void main() {
  late FakeWebServer web;
  final httpConfig = HttpClientConfig(
    maxRetries: 1,
    timeout: const Duration(seconds: 5),
  );

  setUp(() async {
    web = await FakeWebServer.start();
  });

  tearDown(() => web.close());

  group('checkRobotsTxt', () {
    test('reads robots.txt on the port of the page', () async {
      web.page(
        '/robots.txt',
        'User-agent: *\nDisallow: /x\n',
        contentType: 'text/plain',
      );
      final message = await checkRobotsTxt(
        '${web.origin}/x?q=1#top',
        httpConfig,
      );
      expect(web.requests, ['/robots.txt']);
      expect(
        message,
        startsWith(
          "Error: The site's robots.txt (${web.origin}/robots.txt) "
          'specifies that autonomous fetching is not allowed',
        ),
      );
    });

    test('no robots.txt on the port of the page allows it', () async {
      expect(await checkRobotsTxt('${web.origin}/x', httpConfig), isNull);
      expect(web.requests, ['/robots.txt']);
    });
  });
}
