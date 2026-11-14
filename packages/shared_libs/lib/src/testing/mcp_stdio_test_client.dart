/// Minimal MCP stdio client for end-to-end tests of the MCP servers.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Minimal MCP stdio client: newline-delimited JSON-RPC, enough to call a
/// tool on a real server process. Meant for tests only.
class McpStdioTestClient {
  McpStdioTestClient(this._process) {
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

  /// Sends a JSON-RPC request and completes with the matching response.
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

  /// Runs the MCP initialize handshake as [clientName].
  Future<void> initialize({String clientName = 'test'}) async {
    await request('initialize', {
      'protocolVersion': '2024-11-05',
      'capabilities': <String, dynamic>{},
      'clientInfo': {'name': clientName, 'version': '0'},
    });
    _process.stdin.writeln(
      jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
    );
  }

  /// Calls [tool] with [arguments] and returns the text of its result.
  Future<String> callTool(String tool, Map<String, dynamic> arguments) async {
    final response = await request('tools/call', {
      'name': tool,
      'arguments': arguments,
      '_meta': {'progressToken': 'test-$_nextId'},
    });
    final result = response['result'] as Map<String, dynamic>;
    final content = result['content'] as List<dynamic>;
    return (content.first as Map<String, dynamic>)['text'] as String;
  }
}
