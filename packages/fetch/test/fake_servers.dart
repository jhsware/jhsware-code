import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A short temp dir: unix socket paths are limited to about 104 bytes.
Future<Directory> createShortTempDir() {
  final system = Directory.systemTemp;
  final base = system.path.length <= 60 ? system : Directory('/tmp');
  return base.createTemp('gb');
}

/// One request that the fake broker received.
class BrokerRequest {
  BrokerRequest(this.method, this.path, this.contentType, this.body);

  final String method;
  final String path;
  final String? contentType;
  final String body;

  Map<String, dynamic> get json => jsonDecode(body) as Map<String, dynamic>;
}

typedef BrokerResponder = Future<void> Function(HttpResponse response);

/// Fake GitHub credential broker on a unix socket. Records each request and
/// answers from a queue; with an empty queue it answers 500.
class FakeBroker {
  FakeBroker._(this._dir, this._server, this.socketPath) {
    _server.listen(_handle);
  }

  final Directory _dir;
  final HttpServer _server;
  final String socketPath;
  final requests = <BrokerRequest>[];
  final _answers = <BrokerResponder>[];

  static Future<FakeBroker> start() async {
    final dir = await createShortTempDir();
    final socketPath = '${dir.path}/b.sock';
    final server = await HttpServer.bind(
      InternetAddress(socketPath, type: InternetAddressType.unix),
      0,
    );
    return FakeBroker._(dir, server, socketPath);
  }

  /// A path in the temp dir of the broker where no socket listens.
  String get missingSocketPath => '${_dir.path}/missing.sock';

  void answerJson(Map<String, Object?> json) =>
      answerRaw(200, jsonEncode(json));

  void answerRaw(int status, String body) => _answers.add((response) async {
    response.statusCode = status;
    response.headers.contentType = ContentType.json;
    response.write(body);
    await response.close();
  });

  /// The next request gets no answer at all.
  void neverAnswer() => _answers.add((_) => Completer<void>().future);

  Future<void> _handle(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    requests.add(
      BrokerRequest(
        request.method,
        request.uri.path,
        request.headers.value(HttpHeaders.contentTypeHeader),
        body,
      ),
    );
    if (_answers.isEmpty) {
      request.response.statusCode = HttpStatus.internalServerError;
      await request.response.close();
      return;
    }
    await _answers.removeAt(0)(request.response);
  }

  Future<void> close() async {
    await _server.close(force: true);
    await _dir.delete(recursive: true);
  }
}

/// Fake web server on loopback for the direct path. Records the path of
/// each request; a path without a page answers 404.
class FakeWebServer {
  FakeWebServer._(this._server) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  final requests = <String>[];
  final _pages = <String, (int, String, String)>{};

  static Future<FakeWebServer> start() async =>
      FakeWebServer._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  String get origin => 'http://127.0.0.1:${_server.port}';
  int get port => _server.port;

  void page(
    String path,
    String body, {
    int status = 200,
    String contentType = 'text/html; charset=utf-8',
  }) => _pages[path] = (status, contentType, body);

  Future<void> _handle(HttpRequest request) async {
    requests.add(request.uri.path);
    final page = _pages[request.uri.path];
    final response = request.response;
    if (page == null) {
      response.statusCode = HttpStatus.notFound;
    } else {
      final (status, contentType, body) = page;
      response.statusCode = status;
      response.headers.set(HttpHeaders.contentTypeHeader, contentType);
      response.write(body);
    }
    await response.close();
  }

  Future<void> close() => _server.close(force: true);
}

/// Collects what is written to stderr inside [withCapturedStderr].
class CapturedStderr implements Stdout {
  final _buffer = StringBuffer();

  String get text => _buffer.toString();

  @override
  void write(Object? object) => _buffer.write(object);

  @override
  void writeln([Object? object = '']) => _buffer.writeln(object);

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// Run [body] with stderr (where `logWarning` writes) sent to [into].
Future<T> withCapturedStderr<T>(
  CapturedStderr into,
  Future<T> Function() body,
) => IOOverrides.runZoned(body, stderr: () => into);
