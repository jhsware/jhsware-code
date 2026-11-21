/// Execution of Dart commands for the dart-runner MCP server.
library;

import 'dart:convert';
import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';

import 'nix_command.dart';

/// Start a long-running Dart command with progress notifications
Future<CallToolResult> startDartCommandWithProgress(
  RequestHandlerExtra extra,
  Directory projectRoot,
  Directory workingDir,
  SessionManager sessionManager,
  String operation,
  List<String> dartArgs, {
  required bool allowFallback,
}) async {
  final cmd = getDartCommand(
    projectRoot,
    dartArgs,
    allowFallback: allowFallback,
  );
  if (cmd.error != null) return cmd.error!;

  final sessionId = sessionManager.createSession(operation, cmd.display);
  final session = sessionManager.getSession(sessionId)!;

  final outputStream = streamCommand(
    workingDir,
    cmd.executable,
    cmd.args,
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
  final response = <String, dynamic>{
    'status': 'completed',
    'session_id': sessionId,
    'operation': operation,
    'command': cmd.display,
    if (workingDir.path != projectRoot.path) 'working_dir': workingDir.path,
    'output': allOutput.toString(),
  };

  return textResult(jsonEncode(response));
}

/// Run a short Dart command synchronously
Future<CallToolResult> runDartCommandSync(
  Directory projectRoot,
  Directory workingDir,
  List<String> dartArgs, {
  required bool allowFallback,
}) async {
  final cmd = getDartCommand(
    projectRoot,
    dartArgs,
    allowFallback: allowFallback,
  );
  if (cmd.error != null) return cmd.error!;

  try {
    final result = await runCommand(workingDir, cmd.executable, cmd.args);

    final output = StringBuffer();
    output.writeln('Command: ${cmd.display}');
    if (workingDir.path != projectRoot.path) {
      output.writeln('Working directory: ${workingDir.path}');
    }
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
    return errorResult('dart-runner:command', e, stackTrace, {
      'command': cmd.display,
    });
  }
}
