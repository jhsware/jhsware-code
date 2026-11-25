import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:jhsware_code_shared_libs/shared_libs.dart';

/// Env var with the path of the unix socket of the GitHub credential broker
/// of the host (set by sysops_server for agent sessions).
///
/// The fetch server never receives a token: the broker makes the GitHub
/// request and adds the token itself. The socket path is used for the
/// connection only; it is never logged and never shown to the model.
const kGithubBrokerSockEnv = 'GITHUB_BROKER_SOCK';

/// Hosts whose https URLs are sent to the broker (exact, lower-cased match).
///
/// This is routing only: the broker checks the URL again.
const kGithubBrokerHosts = {
  'github.com',
  'www.github.com',
  'raw.githubusercontent.com',
  'api.github.com',
};

/// Total time allowed for one broker request (connect, send, read answer).
const kGithubBrokerTimeout = Duration(seconds: 35);

/// Largest broker answer that is read; a larger answer is a broker failure.
const kGithubBrokerMaxAnswerBytes = 6 * 1024 * 1024;

/// Longest error message of the broker that is passed on.
const _maxMessageLength = 300;

/// Path of the broker endpoint of protocol v1. The host part is not used:
/// the connection goes to the unix socket.
final _brokerEndpoint = Uri.parse('http://broker/v1/fetch');

/// Whether [uri] is a GitHub URL that is sent to the broker.
///
/// Only `https`, no user info, the default port and one of
/// [kGithubBrokerHosts] (compared with `==`, never with a suffix match).
bool isGithubBrokerUrl(Uri uri) {
  if (uri.scheme.toLowerCase() != 'https') return false;
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.port != 443) return false;
  return kGithubBrokerHosts.contains(uri.host.toLowerCase());
}

/// Answer of the broker for one URL.
sealed class GithubBrokerAnswer {
  const GithubBrokerAnswer();
}

/// The broker did not handle the URL (`not_github`, `no_token`): fetch it
/// directly, without credentials.
final class GithubBrokerNotHandled extends GithubBrokerAnswer {
  const GithubBrokerNotHandled(this.reason);

  final String reason;
}

/// The broker fetched the URL; use this as the response.
final class GithubBrokerContent extends GithubBrokerAnswer {
  const GithubBrokerContent({
    required this.status,
    required this.contentType,
    required this.body,
    required this.truncated,
    required this.resolved,
  });

  /// HTTP status that GitHub answered.
  final int status;
  final String contentType;

  /// Body of the GitHub answer (already masked by the broker).
  final String body;

  /// Whether the broker cut the body.
  final bool truncated;

  /// The GitHub API URL the broker requested (without scheme).
  final String resolved;
}

/// The broker refused or failed the URL; show [message] to the model and do
/// not fetch the URL directly.
final class GithubBrokerError extends GithubBrokerAnswer {
  const GithubBrokerError(this.code, this.message);

  /// `unsupported_url`, `secrets_locked`, `token_gone`, `redirect_blocked`,
  /// `upstream_failed` or another code of a later broker.
  final String code;

  /// Fixed text of the broker, cut to 300 characters.
  final String message;
}

/// The broker could not be asked (unreachable, timeout, status other than
/// 200, an answer that is not protocol v1): fetch the URL directly.
final class GithubBrokerUnavailable extends GithubBrokerAnswer {
  const GithubBrokerUnavailable([this.kind = 'unknown']);

  /// The kind of the failure, e.g. `timeout`. Never holds the socket path.
  final String kind;
}

/// Client of the GitHub credential broker of the host (protocol v1).
///
/// Sends `POST /v1/fetch` with `{"url": ...}` over the unix socket of
/// [kGithubBrokerSockEnv]. [fetch] never throws.
class GithubBrokerClient {
  GithubBrokerClient(this.socketPath, {Duration timeout = kGithubBrokerTimeout})
    : _timeout = timeout;

  /// Path of the unix socket of the broker. Used for the connection only:
  /// never log it and never put it in a tool result.
  final String socketPath;

  final Duration _timeout;
  HttpClient? _httpClient;

  /// A client for the socket of [kGithubBrokerSockEnv] of [env] (default:
  /// the environment of the process), or null when it is missing or empty.
  static GithubBrokerClient? fromEnvironment([Map<String, String>? env]) {
    final path = (env ?? Platform.environment)[kGithubBrokerSockEnv];
    if (path == null || path.isEmpty) return null;
    return GithubBrokerClient(path);
  }

  HttpClient get _client {
    final existing = _httpClient;
    if (existing != null) return existing;
    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.connectionFactory = (uri, proxyHost, proxyPort) =>
        Socket.startConnect(
          InternetAddress(socketPath, type: InternetAddressType.unix),
          0,
        );
    return _httpClient = client;
  }

  /// Ask the broker for [url]. Every failure is a [GithubBrokerUnavailable].
  Future<GithubBrokerAnswer> fetch(String url) async {
    HttpClientRequest? request;
    Future<GithubBrokerAnswer> exchange() async {
      final req = request = await _client.postUrl(_brokerEndpoint);
      req.persistentConnection = false;
      req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      final payload = utf8.encode(jsonEncode({'url': url}));
      req.contentLength = payload.length;
      req.add(payload);
      final response = await req.close();
      final bytes = await _readAtMost(response, kGithubBrokerMaxAnswerBytes);
      if (bytes == null) return _unavailable('answer too large');
      return _parseAnswer(response.statusCode, bytes);
    }

    // Never log an exception here: a SocketException holds the socket path.
    try {
      return await exchange().timeout(_timeout);
    } on TimeoutException {
      request?.abort();
      return _unavailable('timeout');
    } on SocketException {
      return _unavailable('connection failed');
    } on HttpException {
      return _unavailable('connection closed');
    } on FormatException {
      return _unavailable('invalid answer');
    } catch (_) {
      return _unavailable('unexpected error');
    }
  }

  /// Close the connection pool of the client.
  void close() {
    _httpClient?.close(force: true);
    _httpClient = null;
  }
}

/// Read [stream] up to [maxBytes]; null when it is longer.
Future<Uint8List?> _readAtMost(Stream<List<int>> stream, int maxBytes) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    builder.add(chunk);
    if (builder.length > maxBytes) return null;
  }
  return builder.takeBytes();
}

/// Parse an answer of protocol v1. Throws [FormatException] for a body that
/// is not UTF-8 JSON.
GithubBrokerAnswer _parseAnswer(int statusCode, List<int> bytes) {
  // The body of an answer other than 200 is never read or logged.
  if (statusCode != 200) return _unavailable('status $statusCode');

  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map<String, dynamic>) return _unavailable('invalid answer');

  final handled = decoded['handled'];
  if (handled == false) {
    final reason = decoded['reason'];
    return GithubBrokerNotHandled(reason is String ? reason : '');
  }
  if (handled != true) return _unavailable('invalid answer');

  // An error wins over content: nothing of such an answer is used as page.
  final error = decoded['error'];
  if (error is String) {
    final message = decoded['message'];
    return GithubBrokerError(
      error,
      _cut(message is String ? message : '', _maxMessageLength),
    );
  }

  final status = decoded['status'];
  final body = decoded['body'];
  if (status is int && body is String) {
    final contentType = decoded['content_type'];
    final resolved = decoded['resolved'];
    return GithubBrokerContent(
      status: status,
      contentType: contentType is String ? contentType : '',
      body: body,
      truncated: decoded['truncated'] == true,
      resolved: resolved is String ? resolved : '',
    );
  }
  return _unavailable('invalid answer');
}

String _cut(String text, int maxLength) =>
    text.length <= maxLength ? text : text.substring(0, maxLength);

/// Log the kind of a broker failure (never the socket path or a body).
GithubBrokerUnavailable _unavailable(String kind) {
  logWarning('fetch:github-broker', 'GitHub broker unavailable: $kind');
  return GithubBrokerUnavailable(kind);
}
