import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';

import 'convert_links.dart';
import 'convert_operations.dart';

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
  HttpClientConfig httpConfig,
) async {
  try {
    final result = await fetchUrlWithRetry(
      Uri.parse(url),
      config: httpConfig,
      onRetry: logConvertRetry,
    );

    if (!result.isSuccess) {
      return textResult(
        'Error: Failed to fetch URL. Status: ${result.statusCode}',
      );
    }

    final html = result.body;
    final markdown = convertHtmlToMarkdown(html, includeLinks, includeImages);

    return textResult('# Content from $url\n\n$markdown');
  } on HttpFetchException catch (e) {
    return textResult('Error: ${e.toUserMessage()}');
  } catch (e, stackTrace) {
    return errorResult('fetch-and-transform:fetch-to-markdown', e, stackTrace, {
      'url': url,
    });
  }
}

/// Extract links from URL
Future<CallToolResult> extractLinksFromUrl(
  String url,
  HttpClientConfig httpConfig,
) async {
  try {
    final result = await fetchUrlWithRetry(
      Uri.parse(url),
      config: httpConfig,
      onRetry: logConvertRetry,
    );

    if (!result.isSuccess) {
      return textResult(
        'Error: Failed to fetch URL. Status: ${result.statusCode}',
      );
    }

    final html = result.body;
    return textResult(extractLinks(html, url));
  } on HttpFetchException catch (e) {
    return textResult('Error: ${e.toUserMessage()}');
  } catch (e, stackTrace) {
    return errorResult('fetch-and-transform:html-to-links', e, stackTrace, {
      'url': url,
    });
  }
}
