import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';
import 'package:jhsware_code_dart_runner/src/dart_commands.dart';
import 'package:jhsware_code_dart_runner/src/dart_tool_definition.dart';
import 'package:jhsware_code_dart_runner/src/nix_command.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';

/// Dart Runner MCP Server
///
/// Provides Dart program execution with polling support for long-running processes.
///
/// Usage: dart run bin/dart_runner_mcp.dart --project-dir=PATH1 [--project-dir=PATH2 ...]
void main(List<String> arguments) async {
  final serverArgs = ServerArguments.parse(arguments);

  if (serverArgs.helpRequested) {
    _printUsage();
    exit(0);
  }

  // --operations=<list>: register only those operations, and always the
  // session operations that read their results. An unknown name is a
  // start-up error, never a silently dropped operation.
  final List<String> operations;
  try {
    operations = registeredOperations(
      all: dartValidOperations,
      only: serverArgs.operations,
      alwaysRegistered: runnerSessionOperations,
    );
  } on ArgumentError catch (e) {
    stderr.writeln('Error: --operations: ${e.message}');
    exit(1);
  }
  // Validate required arguments
  if (serverArgs.projectDirs.isEmpty) {
    stderr.writeln('Error: at least one --project-dir is required');
    stderr.writeln('');
    _printUsage();
    exit(1);
  }

  // Validate all project directories exist
  for (final dir in serverArgs.projectDirs) {
    final workingDir = Directory(dir);
    if (!await workingDir.exists()) {
      stderr.writeln('Error: Project path does not exist: $dir');
      exit(1);
    }
  }

  logInfo('dart-runner', 'Dart Runner MCP Server starting...');
  logInfo('dart-runner', 'Project dirs: ${serverArgs.projectDirs.join(", ")}');
  if (serverArgs.allowToolchainFallback) {
    logWarning(
      'dart-runner',
      '--allow-toolchain-fallback is set: projects that declare '
          'shell.nix/flake.nix but lack nix-shell/nix will fall back to '
          'the system dart with a warning (pinned SDK will NOT be used).',
    );
  }

  // Prime the nix-kind cache and log detected nix projects so operators
  // can see at a glance which projects will be wrapped in nix-shell.
  for (final dir in serverArgs.projectDirs) {
    final kind = detectNixKind(Directory(dir));
    switch (kind) {
      case NixKind.shellNix:
        logInfo(
          'dart-runner',
          'Detected shell.nix in $dir — dart commands will run via nix-shell.',
        );
      case NixKind.flakeNix:
        logInfo(
          'dart-runner',
          'Detected flake.nix in $dir — dart commands will run via nix develop.',
        );
      case NixKind.none:
        break;
    }
  }

  final sessionManager = SessionManager();

  final server = McpServer(
    Implementation(name: 'jhsware_code_dart_runner', version: '1.0.0'),
    options: McpServerOptions(
      capabilities: ServerCapabilities(tools: ServerCapabilitiesTools()),
    ),
  );

  // Register the dart-runner tool with the operations this server serves.
  server.registerTool(
    'dart-runner',
    description: dartToolDescriptionFor(
      operations,
      restricted: serverArgs.operations != null,
    ),
    inputSchema: dartToolInputSchemaFor(operations),
    callback: (args, extra) =>
        _handleDartRunner(args, extra, serverArgs, sessionManager, operations),
  );

  final transport = StdioServerTransport();
  await server.connect(transport);
  logInfo('dart-runner', 'Dart Runner MCP Server running on stdio');
}

void _printUsage() {
  stderr.writeln(
    'Usage: dart_runner_mcp --project-dir=PATH1 [--project-dir=PATH2 ...] '
    '[--operations=a,b,c]',
  );
  stderr.writeln('');
  stderr.writeln('Options:');
  stderr.writeln(
    '  --project-dir=PATH             Path to a project directory (required, can be repeated)',
  );
  stderr.writeln(
    '  --allow-toolchain-fallback     When shell.nix/flake.nix is present but',
  );
  stderr.writeln(
    '                                 nix-shell/nix is missing, log a warning and',
  );
  stderr.writeln(
    '                                 fall back to the system dart instead of erroring.',
  );
  stderr.writeln(
    '  --operations=a,b,c             Register only these operations, plus '
    'get_output,',
  );
  stderr.writeln(
    '                                 list_sessions and cancel (e.g. '
    '--operations=pub-get,analyze,test).',
  );
  stderr.writeln(
    '                                 An unknown name exits with code 1. '
    'Valid: ${dartValidOperations.join(', ')}',
  );
  stderr.writeln('  --help, -h                     Show this help message');
}

/// Operations that read the package config. Refused in a git worktree that
/// has none of its own (see missingWorktreePackageConfig).
const _guardedOperations = {'analyze', 'test', 'run', 'pub-run'};

/// Operations that run no command. Never refused for a worktree-side
/// project_dir (see worktreeProjectDirMismatch).
const _sessionOperations = {'get_output', 'list_sessions', 'cancel'};

Future<CallToolResult> _handleDartRunner(
  Map<String, dynamic> args,
  RequestHandlerExtra extra,
  ServerArguments serverArgs,
  SessionManager sessionManager,
  List<String> operations,
) async {
  // Validate project_dir is present and valid. Worktree aliases are
  // accepted: the caller may pass the repository dir when its provisioned
  // worktree is registered, or vice versa (see resolveProjectDirAlias).
  final requestedDir = args['project_dir'] as String?;
  if (requireString(requestedDir, 'project_dir') case final error?) {
    return error;
  }
  final projectDir = resolveProjectDirAlias(
    requestedDir!,
    serverArgs.projectDirs,
  );
  if (projectDir == null) {
    return validationError(
      'project_dir',
      'project_dir must be one of: ${serverArgs.projectDirs.join(", ")}',
    );
  }

  final operation = args['operation'] as String?;
  if (serverArgs.operations != null) {
    if (operationNotRegisteredError(
          operation,
          operations,
          startedWith: '--operations',
        )
        case final error?) {
      return error;
    }
  }
  if (requireStringOneOf(operation, 'operation', dartValidOperations)
      case final error?) {
    return error;
  }

  // A worktree-side project_dir aliased to the main checkout would run on
  // the main checkout's files. Point to working_dir=.worktrees/<slug>.
  if (!_sessionOperations.contains(operation)) {
    if (worktreeProjectDirMismatch(
          requested: requestedDir,
          resolvedProjectDir: projectDir,
          workingDir: args['working_dir'] as String?,
        )
        case final message?) {
      return validationError('project_dir', message);
    }
  }

  // Toolchain detection (shell.nix / flake.nix) stays anchored on the
  // registered project dir, also when working_dir is inside a worktree.
  final projectRoot = Directory(projectDir);
  final allowFallback = serverArgs.allowToolchainFallback;

  // Resolve optional working_dir for command-executing operations
  final workingDirArg = args['working_dir'] as String?;
  final resolved = resolveWorkingDir(projectRoot, workingDirArg);
  if (resolved.error != null) {
    return validationError('working_dir', resolved.error!);
  }
  final workingDir = resolved.directory!;

  // A fresh git worktree has no package config of its own. Refuse rather
  // than let Dart resolve packages through the main checkout.
  if (_guardedOperations.contains(operation)) {
    if (missingWorktreePackageConfig(workingDir) case final message?) {
      return validationError('project_dir', message);
    }
  }

  try {
    switch (operation) {
      case 'analyze':
        final target = args['target'] as String?;
        return startDartCommandWithProgress(
          extra,
          projectRoot,
          workingDir,
          sessionManager,
          'analyze',
          ['analyze', ?target, ...?_getExtraArgs(args)],
          allowFallback: allowFallback,
        );

      case 'test':
        final target = args['target'] as String?;
        final reporter = args['reporter'] as String? ?? defaultTestReporter;
        if (requireOneOf(reporter, 'reporter', testReporters)
            case final error?) {
          return error;
        }
        return startDartCommandWithProgress(
          extra,
          projectRoot,
          workingDir,
          sessionManager,
          'test',
          ['test', '--reporter', reporter, ?target, ...?_getExtraArgs(args)],
          allowFallback: allowFallback,
        );

      case 'run':
        final target = args['target'] as String?;
        return startDartCommandWithProgress(
          extra,
          projectRoot,
          workingDir,
          sessionManager,
          'run',
          ['run', ?target, ...?_getExtraArgs(args)],
          allowFallback: allowFallback,
        );
      case 'format':
        // No default target: formatting the whole project is destructive
        // and must be an explicit choice by the caller.
        final target = args['target'] as String?;
        if (requireString(target, 'target') case final error?) {
          return error;
        }
        return await runDartCommandSync(projectRoot, workingDir, [
          'format',
          target!,
          ...?_getExtraArgs(args),
        ], allowFallback: allowFallback);
      case 'pub-get':
        return await runDartCommandSync(projectRoot, workingDir, [
          'pub',
          'get',
          ...?_getExtraArgs(args),
        ], allowFallback: allowFallback);

      case 'pub-overrides':
        return await pubOverridesResult(workingDir);

      case 'pub-run':
        final target = args['target'] as String?;
        if (requireString(target, 'target') case final error?) {
          return error;
        }
        return startDartCommandWithProgress(
          extra,
          projectRoot,
          workingDir,
          sessionManager,
          'pub-run',
          ['pub', 'run', target!, ...?_getExtraArgs(args)],
          allowFallback: allowFallback,
        );

      case 'get_output':
        final sessionId = args['session_id'] as String?;
        final chunkIndex = (args['chunk_index'] as num?)?.toInt() ?? 0;
        final maxChunks = ((args['max_chunks'] as num?)?.toInt() ?? 50).clamp(
          1,
          200,
        );
        return sessionOutputResult(
          sessionManager,
          sessionId,
          chunkIndex,
          maxChunks,
        );

      case 'list_sessions':
        return listSessionsResult(sessionManager);

      case 'cancel':
        final sessionId = args['session_id'] as String?;
        return await cancelSessionResult(sessionManager, sessionId);

      default:
        return validationError('operation', 'Unknown operation: $operation');
    }
  } catch (e, stackTrace) {
    return errorResult('dart-runner:$operation', e, stackTrace, {
      'operation': operation,
    });
  }
}

List<String>? _getExtraArgs(Map<String, dynamic> args) {
  final extraArgs = args['args'];
  if (extraArgs is List) {
    return extraArgs.cast<String>();
  }
  return null;
}
