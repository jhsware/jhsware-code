@Timeout(Duration(minutes: 3))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Minimal MCP stdio client: newline-delimited JSON-RPC, enough to call the
/// dart-runner tool on a real server process.
class _McpClient {
  _McpClient(this._process) {
    _process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(_onLine);
    _process.stderr.drain<void>();
  }

  final Process _process;
  final _pending = <int, Completer<Map<String, dynamic>>>{};
  var _nextId = 1;

  void _onLine(String line) {
    final Object? message;
    try {
      message = jsonDecode(line);
    } on FormatException {
      return; // not a protocol line
    }
    if (message is! Map<String, dynamic>) return;
    final id = message['id'];
    final isResponse =
        message.containsKey('result') || message.containsKey('error');
    if (id is int && isResponse) _pending.remove(id)?.complete(message);
  }

  Future<Map<String, dynamic>> request(
    String method,
    Map<String, dynamic> params,
  ) {
    final id = _nextId++;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    _process.stdin.writeln(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': method,
        'params': params,
      }),
    );
    return completer.future;
  }

  Future<void> initialize() async {
    await request('initialize', {
      'protocolVersion': '2024-11-05',
      'capabilities': <String, dynamic>{},
      'clientInfo': {'name': 'worktree-guard-test', 'version': '0'},
    });
    _process.stdin.writeln(
      jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
    );
  }

  /// Calls the dart-runner tool and returns the text of its result.
  Future<String> callRunner(Map<String, dynamic> arguments) async {
    final response = await request('tools/call', {
      'name': 'dart-runner',
      'arguments': arguments,
      '_meta': {'progressToken': 'guard-$_nextId'},
    });
    final result = response['result'] as Map<String, dynamic>;
    final content = result['content'] as List<dynamic>;
    return (content.first as Map<String, dynamic>)['text'] as String;
  }
}

void main() {
  late Directory tmp;
  late String worktree;
  late Process server;
  late _McpClient client;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('dart_runner_worktree_guard_');
    final repo = p.join(tmp.path, 'repo');
    worktree = p.join(repo, '.worktrees', 'fix-1');

    // The main checkout has a package config: the one Dart would wrongly
    // fall back to from a fresh worktree.
    File(p.join(repo, '.dart_tool', 'package_config.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages": []}');

    File(p.join(worktree, 'pubspec.yaml'))
      ..createSync(recursive: true)
      ..writeAsStringSync('name: guard_probe\nenvironment:\n  sdk: ^3.9.0\n');
    File(p.join(worktree, 'lib', 'probe.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('int answer() => 42;\n');

    server = await Process.start(Platform.resolvedExecutable, [
      'bin/dart_runner_mcp.dart',
      '--project-dir=$worktree',
    ]);
    client = _McpClient(server);
    await client.initialize();
  });

  tearDown(() {
    server.kill();
    tmp.deleteSync(recursive: true);
  });

  test('fresh worktree: analyze is refused until pub-get has run', () async {
    final refused = await client.callRunner({
      'project_dir': worktree,
      'operation': 'analyze',
    });
    expect(refused, startsWith('Error: '));
    expect(refused, contains('no .dart_tool/package_config.json of its own'));
    expect(refused, contains('pub-get'));

    // Operations that do not read the package config stay available.
    final sessions = await client.callRunner({
      'project_dir': worktree,
      'operation': 'list_sessions',
    });
    expect(sessions, contains('"sessions"'));

    // The remedy itself is never refused.
    final pubGet = await client.callRunner({
      'project_dir': worktree,
      'operation': 'pub-get',
    });
    expect(pubGet, contains('Exit code: 0'));
    expect(
      File(p.join(worktree, '.dart_tool', 'package_config.json')).existsSync(),
      isTrue,
    );

    final analyzed = await client.callRunner({
      'project_dir': worktree,
      'operation': 'analyze',
    });
    expect(analyzed, isNot(contains('of its own')));
    expect(analyzed, contains('"status":"completed"'));
    expect(analyzed, contains('No issues found'));
  });
}
