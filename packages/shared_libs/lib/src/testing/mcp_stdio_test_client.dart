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

  /// Lists the server's tools (`tools/list`).
  Future<List<Map<String, dynamic>>> listTools() async {
    final response = await request('tools/list', <String, dynamic>{});
    final result = response['result'] as Map<String, dynamic>;
    return (result['tools'] as List<dynamic>).cast<Map<String, dynamic>>();
  }

  /// The listed [tool] (`tools/list`): its description and input schema.
  Future<Map<String, dynamic>> describeTool(String tool) async {
    final tools = await listTools();
    return tools.firstWhere((t) => t['name'] == tool);
  }

  /// The `operation` enum of [tool]'s input schema, as `tools/list` shows
  /// it: what an agent can call.
  Future<List<String>> operationEnum(String tool) async {
    final schema = (await describeTool(tool))['inputSchema'] as Map;
    final properties = schema['properties'] as Map;
    final operation = properties['operation'] as Map;
    return (operation['enum'] as List<dynamic>).cast<String>();
  }

  /// Calls [tool] with [arguments] and returns the text of its result.
  ///
  /// A JSON-RPC error (for example arguments the input schema refuses) is
  /// returned as `JSON-RPC error <code>: <message>`.
  Future<String> callTool(String tool, Map<String, dynamic> arguments) async {
    final response = await request('tools/call', {
      'name': tool,
      'arguments': arguments,
      '_meta': {'progressToken': 'test-$_nextId'},
    });
    if (response['error'] case final Map<String, dynamic> error) {
      return 'JSON-RPC error ${error['code']}: ${error['message']}';
    }
    final result = response['result'] as Map<String, dynamic>;
    final content = result['content'] as List<dynamic>;
    return (content.first as Map<String, dynamic>)['text'] as String;
  }
}
