/// Execution of Flutter commands for the flutter-runner MCP server.
library;

import 'dart:convert';
import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';

import 'fvm_resolver.dart';

/// Start a long-running Flutter command with progress notifications
Future<CallToolResult> startFlutterCommandWithProgress(
  RequestHandlerExtra extra,
  Directory workingDir,
  SessionManager sessionManager,
  bool useFvm,
  String operation,
  List<String> flutterArgs,
) async {
  final (executable, cmdArgs) = flutterCommand(useFvm, flutterArgs);
  final commandStr = useFvm
      ? 'fvm flutter ${flutterArgs.join(' ')}'
      : 'flutter ${flutterArgs.join(' ')}';

  final sessionId = sessionManager.createSession(operation, commandStr);
  final session = sessionManager.getSession(sessionId)!;

  final outputStream = streamCommand(
    workingDir,
    executable,
    cmdArgs,
    onProcessStarted: (process) => session.setProcess(process),
  );

  final allOutput = StringBuffer();
  var chunkCount = 0;

  await for (final chunk in outputStream) {
    session.chunks.add(chunk);
    allOutput.write(chunk);
    chunkCount++;

    // Send progress notification with latest output
    await extra.sendProgress(
      chunkCount.toDouble(),
      message: 'Running $operation... (${allOutput.length} chars received)',
    );
  }

  session.isComplete = true;

  // Return final complete result
  final response = {
    'status': 'completed',
    'session_id': sessionId,
    'operation': operation,
    'command': commandStr,
    'output': allOutput.toString(),
  };

  return textResult(jsonEncode(response));
}

/// Run a short Flutter command synchronously
Future<CallToolResult> runFlutterCommandSync(
  Directory workingDir,
  bool useFvm,
  List<String> flutterArgs,
) async {
  try {
    final (executable, args) = flutterCommand(useFvm, flutterArgs);
    final commandStr = useFvm
        ? 'fvm flutter ${flutterArgs.join(' ')}'
        : 'flutter ${flutterArgs.join(' ')}';

    final result = await runCommand(workingDir, executable, args);

    final output = StringBuffer();
    output.writeln('Command: $commandStr');
    output.writeln('Exit code: ${result.exitCode}');
    output.writeln('');

    if ((result.stdout as String).isNotEmpty) {
      output.writeln('Output:');
      output.writeln(result.stdout);
    }

    if ((result.stderr as String).isNotEmpty) {
      output.writeln('Errors:');
      output.writeln(result.stderr);
    }

    return textResult(output.toString());
  } catch (e, stackTrace) {
    return errorResult('flutter-runner:command', e, stackTrace, {
      'command': 'flutter ${flutterArgs.join(' ')}',
    });
  }
}
