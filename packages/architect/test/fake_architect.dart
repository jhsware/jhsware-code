import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:jhsware_code_architect/architect_mcp.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The text of a tool result.
String textOf(CallToolResult r) => (r.content.first as TextContent).text;

/// What each dispatchArchitect test needs: a project folder, the fake
/// server, a client, and a configured [config] (HOME is the temporary
/// folder, so no real `~/.architect` CA is picked up).
class ToolFixture {
  ToolFixture._(this.tmp, this.project, this.fake, this.client) {
    config = parseConfig([
      '--project-dir=$project',
      '--server-url=${fake.url}',
      '--token=tok',
    ]);
  }

  static Future<ToolFixture> start(String prefix) async {
    final tmp = Directory.systemTemp.createTempSync(prefix);
    final project = p.join(tmp.path, 'billing_service');
    Directory(project).createSync();
    final fake = await FakeArchitect.start();
    final client = ArchitectApiClient(
      baseUrl: fake.url,
      client: http.Client(),
      token: 'tok',
    );
    return ToolFixture._(tmp, project, fake, client);
  }

  final Directory tmp;
  final String project;
  final FakeArchitect fake;
  final ArchitectApiClient client;
  late ArchitectConfig config;

  ArchitectConfig parseConfig(List<String> args) =>
      ArchitectConfig.parse(args, env: {'HOME': tmp.path});

  Future<String> call(Map<String, dynamic> args) async =>
      textOf(await dispatchArchitect(args, client, config));

  Future<String> callOp(String op, [Map<String, dynamic>? more]) =>
      call({'operation': op, 'project_dir': project, ...?more});

  /// The one request the fake received.
  RecordedRequest only() {
    expect(fake.requests, hasLength(1));
    return fake.requests.single;
  }

  Future<void> close() async {
    client.close();
    await fake.close();
    tmp.deleteSync(recursive: true);
  }
}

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
