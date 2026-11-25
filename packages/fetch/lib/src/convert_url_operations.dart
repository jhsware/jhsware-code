import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';

import 'convert_links.dart';
import 'convert_operations.dart';
import 'github_broker_client.dart';
import 'page_fetcher.dart';

/// Logger for retry attempts
void logConvertRetry(
  int attempt,
  int maxAttempts,
  HttpFetchException error,
  Duration nextDelay,
) {
  logWarning(
    'convert',
    'Retry $attempt/$maxAttempts after ${error.type.name}: waiting ${nextDelay.inMilliseconds}ms',
  );
}

/// Fetch URL and convert to Markdown
Future<CallToolResult> convertUrl(
  String url,
  bool includeLinks,
  bool includeImages,
  HttpClientConfig httpConfig, {
  GithubBrokerClient? broker,
}) async {
  try {
    final PageFetched page;
    switch (await fetchPage(
      url,
      httpConfig: httpConfig,
      checkRobots: false,
      broker: broker,
      onRetry: logConvertRetry,
    )) {
      case PageFetchRefused(:final message):
        return textResult(message);
      case final PageFetched fetched:
        page = fetched;
    }
    final result = page.result;

    if (!result.isSuccess) {
      return textResult(
        'Error: Failed to fetch URL. Status: ${result.statusCode}',
      );
    }

    final html = result.body;
    final markdown = convertHtmlToMarkdown(html, includeLinks, includeImages);

    return textResult('# Content from $url\n\n$markdown');
  } catch (e, stackTrace) {
    return errorResult('fetch-and-transform:fetch-to-markdown', e, stackTrace, {
      'url': url,
    });
  }
}

/// Extract links from URL
Future<CallToolResult> extractLinksFromUrl(
  String url,
  HttpClientConfig httpConfig, {
  GithubBrokerClient? broker,
}) async {
  try {
    final PageFetched page;
    switch (await fetchPage(
      url,
      httpConfig: httpConfig,
      checkRobots: false,
      broker: broker,
      onRetry: logConvertRetry,
    )) {
      case PageFetchRefused(:final message):
        return textResult(message);
      case final PageFetched fetched:
        page = fetched;
    }
    final result = page.result;

    if (!result.isSuccess) {
      return textResult(
        'Error: Failed to fetch URL. Status: ${result.statusCode}',
      );
    }

    final html = result.body;
    return textResult(extractLinks(html, url));
  } catch (e, stackTrace) {
    return errorResult('fetch-and-transform:html-to-links', e, stackTrace, {
      'url': url,
    });
  }
}
