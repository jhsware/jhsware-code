import 'dart:io';

import 'package:jhsware_code_architect/architect_mcp.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart' show logInfo;
import 'package:mcp_dart/mcp_dart.dart';

/// Architect MCP Server.
///
/// Reads what an architect_server has published about a project (brief,
/// guidelines, patterns, active targets, its place on the map) and sends
/// messages to the architect's inbox, over HTTPS (`/ext/v1`). It cannot
/// change anything in Architect. Design: architect_server
/// `docs/architecture/external-architect-mcp.md`.
///
/// Starts without a server or a token too: every operation then answers one
/// "not configured" error, so a missing Architect never stops a session.
///
/// Usage:
///   architect_mcp --project-dir=PATH [--project-dir=PATH2 ...] \
///     [--server-url=URL] [--ca-cert=PATH] [--insecure]
///   with the token in ARCHITECT_SERVER_TOKEN (or --token=TOKEN).
void main(List<String> arguments) async {
  final ArchitectConfig config;
  final ArchitectApiClient client;
  try {
    config = ArchitectConfig.parse(arguments);
    if (config.helpRequested) {
      _printUsage();
      exit(0);
    }
    client = ArchitectApiClient.fromConfig(config);
  } on ArchitectConfigException catch (e) {
    stderr.writeln('Error: ${e.message}\n');
    _printUsage();
    exit(1);
  }

  final server = McpServer(
    Implementation(name: 'jhsware_code_architect', version: '1.0.0'),
    options: McpServerOptions(
      capabilities: ServerCapabilities(tools: ServerCapabilitiesTools()),
    ),
  );

  registerArchitectTool(server, config, client);

  logInfo(
    'architect',
    config.isConfigured
        ? 'server ${config.serverUrl}, token set'
              '${config.caCertPath != null ? ', CA ${config.caCertPath}' : ''}'
              '${config.insecure ? ', TLS verification off' : ''}'
        : 'not configured: every operation answers "$architectNotConfigured"',
  );

  final transport = StdioServerTransport();
  await server.connect(transport);
  stderr.writeln('Architect MCP Server running on stdio');
}

void _printUsage() {
  stderr.writeln(
    'Usage: jhsware-code-architect --project-dir=PATH '
    '[--project-dir=PATH2 ...] [--server-url=URL] [--token=TOKEN] '
    '[--ca-cert=PATH] [--insecure]',
  );
  stderr.writeln('');
  stderr.writeln('Options (environment fallback in parentheses):');
  stderr.writeln(
    '  --project-dir=PATH   Project directory (repeatable, required, '
    'must exist)',
  );
  stderr.writeln(
    '  --server-url=URL     architect_server base URL '
    '(ARCHITECT_SERVER_URL; default ${ArchitectConfig.defaultServerUrl})',
  );
  stderr.writeln(
    '  --token=TOKEN        mcp token (ARCHITECT_SERVER_TOKEN; prefer the '
    'environment)',
  );
  stderr.writeln(
    '  --ca-cert=PATH       Trust this CA (ARCHITECT_SERVER_CA_CERT; default '
    '~/.architect/public/ca.crt when it exists)',
  );
  stderr.writeln(
    '  --insecure           Skip TLS verification, development only '
    '(ARCHITECT_SERVER_INSECURE=true)',
  );
  stderr.writeln('  --help, -h           Show this help');
  stderr.writeln('');
  stderr.writeln(
    'Only the --flag=value form is accepted; any other argument is an error.',
  );
  stderr.writeln(
    'Without a token the server still starts, and every operation answers '
    '"not configured".',
  );
  stderr.writeln('Issue a token on the architect_server host (printed once):');
  stderr.writeln(
    '  architect_server token issue --name "claude-code on <host>" '
    '--owner <email>',
  );
}
