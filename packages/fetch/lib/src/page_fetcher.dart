import 'package:jhsware_code_shared_libs/shared_libs.dart';

import 'fetch_helpers.dart';
import 'github_broker_client.dart';

/// Appended when the broker was unavailable and the direct fetch ended with
/// 401, 403 or 404.
const kBrokerUnavailableNote =
    ' GitHub credentials of the host were not available for this request.';

/// Appended when GitHub answered the broker with 401 or 403.
const kTokenRefusedNote =
    ' The GitHub token of this session was refused for this repository.';

/// Direct fetch of a URL ([fetchUrlWithRetry] outside of tests).
typedef DirectFetch =
    Future<HttpFetchResult> Function(
      Uri uri, {
      HttpClientConfig? config,
      RetryLogger? onRetry,
    });

/// robots.txt check ([checkRobotsTxt] outside of tests).
typedef RobotsCheck =
    Future<String?> Function(String url, HttpClientConfig httpConfig);

/// What [fetchPage] got for a URL.
sealed class PageFetchOutcome {
  const PageFetchOutcome();
}

/// The page was fetched, directly or through the GitHub broker of the host.
final class PageFetched extends PageFetchOutcome {
  const PageFetched(this.result, {this.viaBroker = false});

  final HttpFetchResult result;

  /// Whether the broker fetched the page ([result] is then always 2xx).
  final bool viaBroker;
}

/// The page was not fetched; [message] is the complete text for the model.
final class PageFetchRefused extends PageFetchOutcome {
  const PageFetchRefused(this.message);

  final String message;
}

/// Fetch [url] for a tool: the one entry point of `fetch`, `fetch-links` and
/// the URL operations of `fetch-and-transform`.
///
/// 1. Only http and https URLs are fetched.
/// 2. With a [broker], a GitHub URL ([isGithubBrokerUrl]) goes to the broker
///    first. Content or an error of the broker is final: no robots.txt check
///    and no other request. When the broker does not handle the URL or is
///    unavailable, the URL is fetched directly.
/// 3. Directly: robots.txt when [checkRobots], then [directFetch].
///
/// [directFetch] and [robotsCheck] are for tests.
Future<PageFetchOutcome> fetchPage(
  String url, {
  required HttpClientConfig httpConfig,
  required bool checkRobots,
  GithubBrokerClient? broker,
  RetryLogger? onRetry,
  DirectFetch directFetch = fetchUrlWithRetry,
  RobotsCheck robotsCheck = checkRobotsTxt,
}) async {
  final Uri uri;
  try {
    uri = Uri.parse(url);
  } on FormatException catch (e) {
    return PageFetchRefused('Error: Invalid URL: $e');
  }
  if (!uri.hasScheme || (!uri.isScheme('http') && !uri.isScheme('https'))) {
    return const PageFetchRefused(
      'Error: Invalid URL scheme. Must be http or https.',
    );
  }

  var brokerUnavailable = false;
  if (broker != null && isGithubBrokerUrl(uri)) {
    final answer = await broker.fetch(url);
    switch (answer) {
      case GithubBrokerContent():
        return _fromBrokerContent(answer);
      case GithubBrokerError(:final code, :final message):
        return PageFetchRefused(
          'Error: GitHub access through the host failed ($code): $message',
        );
      case GithubBrokerNotHandled():
        break;
      case GithubBrokerUnavailable():
        brokerUnavailable = true;
    }
  }

  if (checkRobots) {
    final robotsResult = await robotsCheck(url, httpConfig);
    if (robotsResult != null) {
      return PageFetchRefused(robotsResult);
    }
  }

  try {
    final result = await directFetch(uri, config: httpConfig, onRetry: onRetry);
    return PageFetched(result);
  } on HttpFetchException catch (e) {
    final note =
        brokerUnavailable && const {401, 403, 404}.contains(e.statusCode)
        ? kBrokerUnavailableNote
        : '';
    return PageFetchRefused('Error: ${e.toUserMessage()}$note');
  }
}

/// A 2xx answer of GitHub is the page; another status is shown as the error
/// that a direct fetch would give for it.
PageFetchOutcome _fromBrokerContent(GithubBrokerContent content) {
  final status = content.status;
  if (status >= 200 && status < 300) {
    return PageFetched(
      HttpFetchResult(
        statusCode: status,
        body: content.body,
        headers: {'content-type': content.contentType},
      ),
      viaBroker: true,
    );
  }
  final error = HttpFetchException(
    type: switch (status) {
      429 => HttpErrorType.rateLimited,
      >= 500 => HttpErrorType.serverError,
      >= 400 => HttpErrorType.clientError,
      _ => HttpErrorType.unknown,
    },
    message: 'GitHub answered status $status',
    statusCode: status,
  );
  final note = status == 401 || status == 403 ? kTokenRefusedNote : '';
  return PageFetchRefused('Error: ${error.toUserMessage()}$note');
}
