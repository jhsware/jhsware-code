import 'dart:convert';
import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';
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

  // Register the dart-runner tool
  server.registerTool(
    'dart-runner',
    description: '''Run Dart commands with support for long-running processes.

Operations:
- analyze: Run 'dart analyze' to check for errors (supports target file/directory)
- test: Run 'dart test' to execute tests
- run: Run 'dart run' to execute a Dart program
- format: Run 'dart format' on the given target file or directory (target is REQUIRED)
- pub-get: Run 'dart pub get' to fetch dependencies
- pub-run: Run 'dart pub run <package> [args...]' - used for code generation
           (e.g. target='build_runner', args=['build', '--delete-conflicting-outputs']).
           The target parameter is REQUIRED and specifies the package to run.
           Note: For modern Dart projects, prefer the 'run' operation with
           target='<package>:<executable>' (e.g. 'build_runner:build_runner').
- get_output: Get output chunks from a running or completed session
- list_sessions: List all active sessions
- cancel: Cancel a running session

For long-running operations (analyze, test, run), a session_id is returned.
Use get_output with the session_id to poll for output.

Use 'working_dir' (optional) to run commands from a sub-directory of project_dir —
useful for monorepo packages (e.g. working_dir='packages/foo' for code generation).
Git worktrees: working_dir='.worktrees/<slug>' (or '.worktrees/<slug>/<sub-dir>')
runs inside the worktree created by the git tool; project_dir stays the main
checkout. In a fresh worktree, run pub-get there first: analyze, test, run and
pub-run are refused until the worktree has its own package config.''',

    inputSchema: ToolInputSchema(
      properties: {
        'project_dir': JsonSchema.string(
          description:
              'Project directory path. Must match one of the registered --project-dir values. REQUIRED for all operations.',
        ),
        'working_dir': JsonSchema.string(
          description:
              'Optional sub-directory within project_dir to run the command from. '
              'Relative path only (no absolute, no "..", no hidden segments, except a leading .worktrees/<slug> to run inside a git worktree). '
              'Example: working_dir="packages/foo" for monorepo code generation.',
        ),

        'operation': JsonSchema.string(
          description: 'The operation to perform',
          enumValues: [
            'analyze',
            'test',
            'run',
            'format',
            'pub-get',
            'pub-run',
            'get_output',
            'list_sessions',
            'cancel',
          ],
        ),
        'target': JsonSchema.string(
          description:
              'Target file or directory for run/test/analyze operations (default: current directory). '
              'REQUIRED for format: the file or directory to format (no default, never the whole project implicitly). '
              'For pub-run this is the package name (REQUIRED), e.g. "build_runner".',
        ),
        'args': JsonSchema.array(
          items: JsonSchema.string(),
          description: 'Additional arguments to pass to the Dart command',
        ),
        'session_id': JsonSchema.string(
          description:
              'Session ID returned from run/test/analyze (required for get_output and cancel)',
        ),
        'chunk_index': JsonSchema.integer(
          description:
              'Starting chunk index for get_output (default: 0). Use to paginate through output.',
        ),
        'max_chunks': JsonSchema.integer(
          description:
              'Maximum number of chunks to return in get_output (default: 50, max: 200)',
        ),
      },
      required: ['project_dir'],
    ),
    callback: (args, extra) =>
        _handleDartRunner(args, extra, serverArgs, sessionManager),
  );

  final transport = StdioServerTransport();
  await server.connect(transport);
  logInfo('dart-runner', 'Dart Runner MCP Server running on stdio');
}

void _printUsage() {
  stderr.writeln(
    'Usage: dart_runner_mcp --project-dir=PATH1 [--project-dir=PATH2 ...]',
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
  stderr.writeln('  --help, -h                     Show this help message');
}

const _validOperations = [
  'analyze',
  'test',
  'run',
  'format',
  'pub-get',
  'pub-run',
  'get_output',
  'list_sessions',
  'cancel',
];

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
  if (requireStringOneOf(operation, 'operation', _validOperations)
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
        return _startDartCommandWithProgress(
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
        return _startDartCommandWithProgress(
          extra,
          projectRoot,
          workingDir,
          sessionManager,
          'test',
          ['test', ?target, ...?_getExtraArgs(args)],
          allowFallback: allowFallback,
        );

      case 'run':
        final target = args['target'] as String?;
        return _startDartCommandWithProgress(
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
        return await _runDartCommandSync(projectRoot, workingDir, [
          'format',
          target!,
          ...?_getExtraArgs(args),
        ], allowFallback: allowFallback);
      case 'pub-get':
        return await _runDartCommandSync(projectRoot, workingDir, [
          'pub',
          'get',
          ...?_getExtraArgs(args),
        ], allowFallback: allowFallback);

      case 'pub-run':
        final target = args['target'] as String?;
        if (requireString(target, 'target') case final error?) {
          return error;
        }
        return _startDartCommandWithProgress(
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

/// Start a long-running Dart command with progress notifications
Future<CallToolResult> _startDartCommandWithProgress(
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
Future<CallToolResult> _runDartCommandSync(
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
