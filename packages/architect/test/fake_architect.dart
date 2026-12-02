import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// One request the fake received.
class RecordedRequest {
  RecordedRequest({
    required this.method,
    required this.path,
    required this.query,
    required this.body,
    required this.authorization,
    required this.accept,
    required this.contentType,
  });
  final String method;
  final String path;
  final Map<String, String> query;
  final String? body;
  final String? authorization;
  final String? accept;
  final String? contentType;

  /// The JSON body, decoded.
  Object? get json => body == null ? null : jsonDecode(body!);

  @override
  String toString() => '$method $path $query';
}

/// A canned answer.
class FakeAnswer {
  FakeAnswer(this.status, this.body, this.contentType);

  /// A JSON answer.
  factory FakeAnswer.json(Object? body, {int status = 200}) =>
      FakeAnswer(status, jsonEncode(body), ContentType.json);

  /// A `text/plain` answer.
  factory FakeAnswer.text(String body, {int status = 200}) =>
      FakeAnswer(status, body, ContentType.text);

  /// The server's error envelope (rest-api §1).
  factory FakeAnswer.error(int status, String code, String message) =>
      FakeAnswer.json({
        'error': {'code': code, 'message': message},
      }, status: status);

  final int status;
  final String body;
  final ContentType contentType;
}

/// An in-process stand-in for architect_server's `/ext/v1` (plain HTTP):
/// records method, path, query and body of every request and answers from
/// [answers], keyed `'<METHOD> <path>'`. A request nobody set up gets the
/// router's `404 "No such route: …"`.
class FakeArchitect {
  FakeArchitect._(this._server) {
    _server.listen(_handle);
  }

  static Future<FakeArchitect> start() async =>
      FakeArchitect._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final requests = <RecordedRequest>[];
  final answers = <String, FakeAnswer>{};

  /// Close this many connections without an answer before answering.
  var drops = 0;

  /// Wait this long before answering.
  Duration? delay;

  String get url => 'http://127.0.0.1:${_server.port}';

  void answer(String method, String path, FakeAnswer answer) =>
      answers['$method $path'] = answer;

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    try {
      final body = await utf8.decoder.bind(req).join();
      requests.add(
        RecordedRequest(
          method: req.method,
          path: req.uri.path,
          query: req.uri.queryParameters,
          body: body.isEmpty ? null : body,
          authorization: req.headers.value('authorization'),
          accept: req.headers.value('accept'),
          contentType: req.headers.value('content-type'),
        ),
      );
      if (drops > 0) {
        drops--;
        final socket = await req.response.detachSocket(writeHeaders: false);
        socket.destroy();
        return;
      }
      if (delay case final d?) await Future<void>.delayed(d);
      final answer =
          answers['${req.method} ${req.uri.path}'] ??
          FakeAnswer.error(
            404,
            'NOT_FOUND',
            'No such route: ${req.method} ${req.uri.path}',
          );
      req.response
        ..statusCode = answer.status
        ..headers.contentType = answer.contentType
        ..write(answer.body);
      await req.response.close();
    } on Object {
      // The client gave up (a timeout test): nothing to answer.
    }
  }
}
