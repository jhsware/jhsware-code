import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'config.dart';

/// The one answer of every operation but `list-projects` when no token is
/// set (O-D6).
const architectNotConfigured =
    'Error: architect is not configured (set ARCHITECT_SERVER_URL and '
    'ARCHITECT_SERVER_TOKEN).';

/// The answer when the server does not know a route this tool calls: it no
/// longer serves this version of `/ext`.
const architectTooOld =
    'Error: this architect tool is too old for the Architect server. '
    'Update the jhsware-code plugin.';

/// An answer of the server with a status of 400 or more.
class ArchitectHttpException implements Exception {
  ArchitectHttpException(
    this.statusCode, {
    required this.message,
    this.code,
    this.envelope = false,
  });
  final int statusCode;

  /// `error.message` of the envelope, or the raw body when there was none.
  final String message;

  /// `error.code` of the envelope.
  final String? code;

  /// Whether the body was the server's error envelope (rest-api §1).
  final bool envelope;

  @override
  String toString() => 'ArchitectHttpException($statusCode $code: $message)';
}

/// The server could not be reached: refused, reset or dropped connection,
/// TLS failure, or no answer within the timeout.
class ArchitectUnreachableException implements Exception {
  ArchitectUnreachableException(this.cause, {this.tls = false});
  final Object cause;

  /// The TLS handshake failed: most often a CA that is not trusted.
  final bool tls;

  @override
  String toString() => 'ArchitectUnreachableException($cause)';
}

/// HTTP client for architect_server's external surface `/ext/v1`
/// (rest-api §11), one method per route of external-architect-mcp §4.
///
/// The project is always named by its folder: `?dir=<absolute path>` with
/// `-` as the project segment (`GET /ext/v1/projects/-/brief?dir=…`).
/// Reads make two attempts on a connection error; the writes make one:
/// `sendMessage`, since the server answers a resend within a day with the
/// earlier code, and `draftDocument`, since a second draft is not
/// recognised as a resend.
class ArchitectApiClient {
  ArchitectApiClient({
    required this.baseUrl,
    required http.Client client,
    this.token,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client;

  final String baseUrl;
  final String? token;
  final Duration timeout;
  final http.Client _client;

  static const _ext = '/ext/v1';
  static const _readAttempts = 2;

  /// Throws [ArchitectConfigException] when the CA file cannot be read.
  factory ArchitectApiClient.fromConfig(ArchitectConfig config) =>
      ArchitectApiClient(
        baseUrl: config.serverUrl,
        token: config.token,
        client: _buildClient(config),
      );

  static http.Client _buildClient(ArchitectConfig config) {
    if (!config.serverUrl.startsWith('https:')) return http.Client();
    final ctx = SecurityContext(withTrustedRoots: true);
    if (config.caCertPath case final ca?) {
      try {
        ctx.setTrustedCertificates(ca);
      } on Exception catch (e) {
        throw ArchitectConfigException(
          'cannot read the CA certificate $ca: '
          '${e is TlsException ? e.message : e}',
        );
      }
    }
    final httpClient = HttpClient(context: ctx);
    if (config.insecure) {
      httpClient.badCertificateCallback = (_, _, _) => true;
    }
    return IOClient(httpClient);
  }

  /// The brief as text, passed through unchanged.
  Future<String> brief(String dir, {String? depth, String? lang, String? fw}) =>
      _text('$_ext/projects/-/brief', {
        'dir': dir,
        'depth': depth,
        'lang': lang,
        'fw': fw,
      });

  /// This project (by [dir]), or another one by its id ([project]).
  Future<Map<String, dynamic>> project({String? dir, String? project}) =>
      project != null
      ? _json('GET', '$_ext/projects/${Uri.encodeComponent(project)}')
      : _json('GET', '$_ext/projects/-', query: {'dir': dir});

  /// The documents that bind [dir]; the whole library when [dir] is null.
  Future<Map<String, dynamic>> documents({
    String? dir,
    String? kind,
    String? tag,
    int? startAt,
    int? limit,
  }) => _json(
    'GET',
    '$_ext/documents',
    query: {
      'dir': dir,
      'kind': kind,
      'tag': tag,
      'start_at': startAt?.toString(),
      'limit': limit?.toString(),
    },
  );

  /// The published text of a document, by code or id.
  Future<String> document(String codeOrId) =>
      _text('$_ext/documents/${Uri.encodeComponent(codeOrId)}', const {});

  /// The active targets that reach [dir], with its state in each.
  Future<Map<String, dynamic>> targets(
    String dir, {
    int? startAt,
    int? limit,
  }) => _json(
    'GET',
    '$_ext/projects/-/targets',
    query: {
      'dir': dir,
      'start_at': startAt?.toString(),
      'limit': limit?.toString(),
    },
  );

  /// One active target, by code or id.
  Future<Map<String, dynamic>> target(String codeOrId) =>
      _json('GET', '$_ext/targets/${Uri.encodeComponent(codeOrId)}');

  /// Sends a message to the inbox; one attempt. `{id, code}`, for a new
  /// message (201) and for a resend the server recognised (200) alike.
  Future<Map<String, dynamic>> sendMessage(
    String dir, {
    required String category,
    required String subject,
    required String body,
    List<String>? refs,
  }) => _json(
    'POST',
    '$_ext/messages',
    body: {
      'dir': dir,
      'category': category,
      'subject': subject,
      'body': body,
      if (refs != null && refs.isNotEmpty) 'refs': refs,
    },
    attempts: 1,
  );

  /// Drafts a new guideline or pattern for a person to review (O-D9); one
  /// attempt, since a request that may have landed must not make a second
  /// draft. `{id, kind, title, letter}`. [dir] only tells the server where
  /// the agent was working. [langs] and [fws] are a pattern's languages and
  /// frameworks, lists of strings; the server checks them.
  Future<Map<String, dynamic>> draftDocument(
    String dir, {
    required String kind,
    required String title,
    String? summary,
    required String body,
    Object? langs,
    Object? fws,
  }) => _json(
    'POST',
    '$_ext/documents',
    body: {
      'dir': dir,
      'kind': kind,
      'title': title,
      'summary': ?summary,
      'body': body,
      'langs': ?langs,
      'fws': ?fws,
    },
    attempts: 1,
  );

  /// What became of a message sent with this token, by code or id.
  Future<Map<String, dynamic>> messageStatus(String idOrCode) =>
      _json('GET', '$_ext/messages/${Uri.encodeComponent(idOrCode)}');

  Future<String> _text(String path, Map<String, String?> query) async {
    final resp = await _send(
      'GET',
      path,
      query: query,
      accept: 'text/plain',
      attempts: _readAttempts,
    );
    return resp.body;
  }

  Future<Map<String, dynamic>> _json(
    String method,
    String path, {
    Map<String, String?> query = const {},
    Map<String, dynamic>? body,
    int attempts = _readAttempts,
  }) async {
    final resp = await _send(
      method,
      path,
      query: query,
      body: body,
      accept: 'application/json',
      attempts: attempts,
    );
    if (resp.body.trim().isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(resp.body);
    if (decoded is Map<String, dynamic>) return decoded;
    throw const FormatException('Architect answered with something not JSON');
  }

  Future<http.Response> _send(
    String method,
    String path, {
    required Map<String, String?> query,
    required String accept,
    required int attempts,
    Map<String, dynamic>? body,
  }) async {
    final params = {
      for (final e in query.entries)
        if (e.value != null && e.value!.isNotEmpty) e.key: e.value!,
    };
    final uri = Uri.parse(
      '$baseUrl$path',
    ).replace(queryParameters: params.isEmpty ? null : params);
    for (var attempt = 1; ; attempt++) {
      try {
        return await _once(method, uri, body, accept);
      } on ArchitectUnreachableException {
        if (attempt >= attempts) rethrow;
      }
    }
  }

  Future<http.Response> _once(
    String method,
    Uri uri,
    Map<String, dynamic>? body,
    String accept,
  ) async {
    final request = http.Request(method, uri);
    request.headers['accept'] = accept;
    if (token != null) request.headers['authorization'] = 'Bearer $token';
    if (body != null) {
      request.headers['content-type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final http.Response resp;
    try {
      resp = await _client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(timeout);
    } on TlsException catch (e) {
      throw ArchitectUnreachableException(e, tls: true);
    } on TimeoutException catch (e) {
      throw ArchitectUnreachableException(e);
    } on SocketException catch (e) {
      throw ArchitectUnreachableException(e);
    } on http.ClientException catch (e) {
      throw ArchitectUnreachableException(e);
    }
    if (resp.statusCode >= 400) throw _httpError(resp);
    return resp;
  }

  void close() => _client.close();
}

ArchitectHttpException _httpError(http.Response resp) {
  try {
    final decoded = jsonDecode(resp.body);
    if (decoded is Map && decoded['error'] is Map) {
      final err = decoded['error'] as Map;
      return ArchitectHttpException(
        resp.statusCode,
        code: err['code']?.toString(),
        message: (err['message'] ?? '').toString(),
        envelope: true,
      );
    }
  } on FormatException {
    // Not the envelope: keep the raw body.
  }
  return ArchitectHttpException(resp.statusCode, message: resp.body.trim());
}

/// The one line an agent reads for a failed call (external-architect-mcp
/// §5). [operation] picks the wording where it matters; [serverUrl] is
/// named when the server cannot be reached.
String architectErrorLine(
  Object error, {
  required String operation,
  required String serverUrl,
}) {
  if (error is ArchitectUnreachableException) {
    final line = 'Error: Architect is not reachable at $serverUrl.';
    if (!error.tls) return line;
    return '$line Its TLS certificate was not accepted: check --ca-cert '
        '(ARCHITECT_SERVER_CA_CERT).';
  }
  if (error is! ArchitectHttpException) return 'Error: $error';
  final message = error.message.trim();
  final drafting = operation == 'draft-document';
  switch (error.statusCode) {
    case 401:
      return 'Error: Architect did not accept the token.';
    case 429 when drafting:
      return 'Error: too many drafts from this agent in the last hour. '
          'Try again later.';
    case 429:
      return 'Error: too many messages from this agent in the last hour. '
          'Try again later.';
    case 422 when drafting:
      return 'Error: the draft looks like it contains a credential. '
          'Remove it and send again.';
    case 422:
      return 'Error: the message looks like it contains a credential. '
          'Remove it and send again.';
    case 413 when drafting:
      return 'Error: the draft is too large (at most 64 KiB).';
    case 404 when !error.envelope || message.startsWith('No such route:'):
      return architectTooOld;
    case 400
        when operation == 'send-message' &&
            message.contains('not known') &&
            !message.contains('Send the message'):
      final them = message.contains(' are not known') ? 'them' : 'it';
      return 'Error: ${_sentence(message)} Send the message without $them, '
          'or with the right code.';
  }
  if (message.isEmpty) {
    return 'Error: Architect answered HTTP ${error.statusCode}.';
  }
  return 'Error: $message';
}

String _sentence(String text) => text.endsWith('.') ? text : '$text.';
