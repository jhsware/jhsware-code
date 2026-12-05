import 'dart:io';

import 'package:jhsware_code_flutter_runner/src/flutter_commands.dart';
import 'package:jhsware_code_flutter_runner/src/flutter_tool_definition.dart';
import 'package:jhsware_code_flutter_runner/src/fvm_resolver.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';

/// Flutter Runner MCP Server
///
/// Provides Flutter program execution via FVM with polling support for long-running processes.
///
/// Usage: dart run bin/flutter_runner_mcp.dart --project-dir=PATH1 [--project-dir=PATH2 ...]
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
      all: flutterValidOperations,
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

  // Resolve FVM usage per project. A project uses FVM when it has a .fvm
  // directory (created by `fvm use <version>`). FVM is not required globally.
  final fvmResolver = FvmResolver(
    allowFallback: serverArgs.allowToolchainFallback,
  );
  if (serverArgs.allowToolchainFallback) {
    logWarning(
      'flutter-runner',
      '--allow-toolchain-fallback is set: projects that declare .fvm but '
          'lack the `fvm` binary will fall back to the system flutter with '
          'a warning (pinned SDK will NOT be used).',
    );
  }
  for (final dir in serverArgs.projectDirs) {
    final resolution = await fvmResolver.resolve(dir);
    if (resolution.fvmBinaryMissing) {
      logWarning(
        'flutter-runner',
        'Project $dir has .fvm but the `fvm` binary is not on PATH. '
            'Flutter commands for this project will fail until fvm is installed. '
            'Install from https://fvm.app/ or restart with --allow-toolchain-fallback.',
      );
    } else if (resolution.useFvm) {
      logInfo('flutter-runner', 'Project $dir -> using fvm (.fvm detected)');
    } else {
      logInfo(
        'flutter-runner',
        'Project $dir -> using system flutter (no .fvm)',
      );
    }
  }

  final sessionManager = SessionManager();

  final server = McpServer(
    Implementation(name: 'jhsware_code_flutter_runner', version: '1.0.0'),
    options: McpServerOptions(
      capabilities: ServerCapabilities(tools: ServerCapabilitiesTools()),
    ),
  );

  // Register the flutter-runner tool with the operations this server serves.
  server.registerTool(
    'flutter-runner',
    description: flutterToolDescriptionFor(
      operations,
      restricted: serverArgs.operations != null,
    ),
    inputSchema: flutterToolInputSchemaFor(operations),
    callback: (args, extra) => _handleFlutterRunner(
      args,
      extra,
      serverArgs,
      sessionManager,
      fvmResolver,
      operations,
    ),
  );

  final transport = StdioServerTransport();
  await server.connect(transport);
  logInfo('flutter-runner', 'Flutter Runner MCP Server running on stdio');
}

void _printUsage() {
  stderr.writeln(
    'Usage: flutter_runner_mcp --project-dir=PATH1 [--project-dir=PATH2 ...] '
    '[--operations=a,b,c]',
  );
  stderr.writeln('');
  stderr.writeln('Options:');
  stderr.writeln(
    '  --project-dir=PATH             Path to a project directory (required, can be repeated)',
  );
  stderr.writeln(
    '  --allow-toolchain-fallback     When .fvm is present but the `fvm` binary is',
  );
  stderr.writeln(
    '                                 missing, log a warning and fall back to the',
  );
  stderr.writeln(
    '                                 system flutter instead of erroring.',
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
    'Valid: ${flutterValidOperations.join(', ')}',
  );
  stderr.writeln('  --help, -h                     Show this help message');
}

/// Operations that read the package config. Refused in a git worktree that
/// has none of its own (see missingWorktreePackageConfig).
const _guardedOperations = {'analyze', 'test', 'run', 'build', 'pub-run'};

/// Operations that run no command. Never refused for a worktree-side
/// project_dir (see worktreeProjectDirMismatch).
const _sessionOperations = {'get_output', 'list_sessions', 'cancel'};

Future<CallToolResult> _handleFlutterRunner(
  Map<String, dynamic> args,
  RequestHandlerExtra extra,
  ServerArguments serverArgs,
  SessionManager sessionManager,
  FvmResolver fvmResolver,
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
  if (requireStringOneOf(operation, 'operation', flutterValidOperations)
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

  final projectRoot = Directory(projectDir);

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

  // Resolve per-project FVM usage (cached). FVM detection anchors at
  // project root, not working_dir.
  final fvmResolution = await fvmResolver.resolve(projectDir);
  if (fvmResolution.fvmBinaryMissing) {
    return validationError(
      'project_dir',
      'Project $projectDir has a .fvm directory but the `fvm` binary was '
          'not found on PATH. Install fvm (https://fvm.app/), or restart '
          'the server with --allow-toolchain-fallback to allow a '
          'warning-and-fallback to the system flutter.',
    );
  }
  final useFvm = fvmResolution.useFvm;
  try {
    switch (operation) {
      case 'analyze':
        final target = args['target'] as String?;
        return startFlutterCommandWithProgress(
          extra,
          workingDir,
          sessionManager,
          useFvm,
          'analyze',
          ['analyze', ?target, ...?_getExtraArgs(args)],
        );

      case 'test':
        final target = args['target'] as String?;
        final reporter = args['reporter'] as String? ?? defaultTestReporter;
        if (requireOneOf(reporter, 'reporter', testReporters)
            case final error?) {
          return error;
        }
        return startFlutterCommandWithProgress(
          extra,
          workingDir,
          sessionManager,
          useFvm,
          'test',
          ['test', '--reporter', reporter, ?target, ...?_getExtraArgs(args)],
        );

      case 'run':
        final device = args['device'] as String?;
        final flavor = args['flavor'] as String?;
        return startFlutterCommandWithProgress(
          extra,
          workingDir,
          sessionManager,
          useFvm,
          'run',
          [
            'run',
            if (device != null) ...['-d', device],
            if (flavor != null) ...['--flavor', flavor],
            ...?_getExtraArgs(args),
          ],
        );

      case 'build':
        final target = args['target'] as String? ?? 'apk';
        final flavor = args['flavor'] as String?;
        return startFlutterCommandWithProgress(
          extra,
          workingDir,
          sessionManager,
          useFvm,
          'build',
          [
            'build',
            target,
            if (flavor != null) ...['--flavor', flavor],
            ...?_getExtraArgs(args),
          ],
        );

      case 'pub-get':
        return await runFlutterCommandSync(workingDir, useFvm, [
          'pub',
          'get',
          ...?_getExtraArgs(args),
        ]);

      case 'pub-overrides':
        return await pubOverridesResult(workingDir);

      case 'pub-run':
        final target = args['target'] as String?;
        if (requireString(target, 'target') case final error?) {
          return error;
        }
        return startFlutterCommandWithProgress(
          extra,
          workingDir,
          sessionManager,
          useFvm,
          'pub-run',
          ['pub', 'run', target!, ...?_getExtraArgs(args)],
        );

      case 'clean':
        return await runFlutterCommandSync(workingDir, useFvm, [
          'clean',
          ...?_getExtraArgs(args),
        ]);

      case 'gen-l10n':
        return await runFlutterCommandSync(workingDir, useFvm, [
          'gen-l10n',
          ...?_getExtraArgs(args),
        ]);

      case 'doctor':
        return await runFlutterCommandSync(workingDir, useFvm, [
          'doctor',
          ...?_getExtraArgs(args),
        ]);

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
    return errorResult('flutter-runner:$operation', e, stackTrace, {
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
