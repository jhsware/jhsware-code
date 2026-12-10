import 'dart:io';

import 'package:mcp_dart/mcp_dart.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:jhsware_code_filesystem/filesystem_mcp.dart';

/// File System MCP Server
///
/// Provides file system operations with restricted access to allowed paths.
/// Allowed paths are resolved from jhsware_code.yaml (or the legacy
/// jhsware-code.yaml) per project.
///
/// Usage: `dart run bin/filesystem_mcp.dart --project-dir=PATH1 [--project-dir=PATH2 ...]`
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
      stderr.writeln('Error: Project directory does not exist: $dir');
      exit(1);
    }
  }

  logInfo('filesystem', 'Filesystem MCP Server starting...');
  logInfo('filesystem', 'Project dirs: ${serverArgs.projectDirs.join(", ")}');
  if (serverArgs.readOnly) {
    logInfo('filesystem', 'Read-only: only reading operations registered');
  }

  final server = McpServer(
    Implementation(name: 'jhsware_code_filesystem', version: '1.0.0'),
    options: McpServerOptions(
      capabilities: ServerCapabilities(tools: ServerCapabilitiesTools()),
    ),
  );

  // Register the file system tool with the operations this server serves:
  // all of them, or only the reading ones with --read-only.
  final operations = registeredOperations(
    all: filesystemValidOperations,
    readOnlySubset: filesystemReadOnlyOperations,
    readOnly: serverArgs.readOnly,
  );
  server.registerTool(
    'filesystem',
    description: filesystemToolDescription(
      operations,
      readOnly: serverArgs.readOnly,
    ),
    inputSchema: filesystemToolInputSchema(
      operations,
      readOnly: serverArgs.readOnly,
    ),
    callback: (args, extra) => _handleFileSystem(args, serverArgs),
  );

  final transport = StdioServerTransport();
  await server.connect(transport);
  logInfo('filesystem', 'Filesystem MCP Server running on stdio');
}

void _printUsage() {
  stderr.writeln(
    'Usage: filesystem_mcp --project-dir=PATH1 [--project-dir=PATH2 ...] '
    '[--read-only]',
  );
  stderr.writeln('');
  stderr.writeln('Options:');
  stderr.writeln(
    '  --project-dir=PATH  Path to a project directory (required, can be repeated)',
  );
  stderr.writeln(
    '  --read-only         Register only list-content, read-file, read-files '
    'and search-text.',
  );
  stderr.writeln(
    '                      Dot-paths are readable except .git and .worktrees; '
    'a path whose real',
  );
  stderr.writeln(
    '                      location (symbolic links resolved) is outside the '
    'project or its',
  );
  stderr.writeln('                      allowed paths is refused.');
  stderr.writeln('  --help, -h          Show this help message');
  stderr.writeln('');
  stderr.writeln(
    'Allowed paths are resolved from jhsware_code.yaml (or legacy jhsware-code.yaml) in each project directory.',
  );
}

Future<CallToolResult> _handleFileSystem(
  Map<String, dynamic> args,
  ServerArguments serverArgs,
) async {
  // Validate project_dir is present and valid. Worktree aliases are
  // accepted: the caller may pass the repository dir when its provisioned
  // worktree is registered, or vice versa (see resolveProjectDirAlias).
  final requestedDir = args['project_dir'] as String?;
  if (requireString(requestedDir, 'project_dir') case final error?) {
    return error;
  }
  final registeredDir = resolveProjectDirAlias(
    requestedDir!,
    serverArgs.projectDirs,
  );
  if (registeredDir == null) {
    return validationError(
      'project_dir',
      'project_dir must be one of: ${serverArgs.projectDirs.join(", ")}',
    );
  }

  // A worktree path that was aliased to the main checkout stands for that
  // worktree: the call works there, with the registered project's allowed
  // paths, or is refused. Going on with the registered dir would read and
  // edit the main checkout's files.
  final target = worktreeProjectDir(
    requestedDir: requestedDir,
    projectDir: registeredDir,
    allowedPaths: ProjectConfigService.getAllowedPaths(
      registeredDir,
      'filesystem',
    ),
    readOnly: serverArgs.readOnly,
  );
  if (target.error case final error?) {
    return validationError('project_dir', error);
  }
  final projectDir = target.projectDir;
  final allowedPaths = target.allowedPaths;

  final operation = args['operation'] as String?;
  final path = args['path'] as String? ?? '.';

  // A read-only server refuses the writing operations before dispatch.
  if (serverArgs.readOnly) {
    if (operationNotRegisteredError(
          operation,
          filesystemReadOnlyOperations,
          startedWith: '--read-only',
        )
        case final error?) {
      return error;
    }
  }

  if (requireStringOneOf(operation, 'operation', filesystemValidOperations)
      case final error?) {
    return error;
  }

  // Reject unknown or misspelled arguments before dispatch — a silently
  // ignored argument can change an operation's meaning (a missing line
  // parameter used to turn edit-file into a whole-file overwrite).
  if (checkUnknownArgs(
        args,
        operation!,
        filesystemAllowedArgsByOperation[operation]!,
      )
      case final error?) {
    return error;
  }

  // Before dispatching: if the caller addressed a file by its absolute
  // location (or escaped project_dir via `..`) and that location lies in
  // a registered project directory, answer with the exact call to make
  // instead of a generic rejection. Multi-project sessions hit this when
  // an agent knows a file's absolute path but not which project_dir
  // serves it.
  final rawPaths = <String>[
    if (operation == 'read-files')
      ...path.split(',').map((p) => p.trim())
    else
      path,
    if (operation == 'extract' && args['destination'] is String)
      args['destination'] as String,
  ];
  for (final raw in rawPaths) {
    final hint = crossProjectPathHint(
      rawPath: raw,
      projectDir: projectDir,
      projectDirs: serverArgs.projectDirs,
    );
    if (hint != null) {
      return validationError('path', hint);
    }
  }

  final workingDir = Directory(projectDir);

  // Create operation handlers for this project. A read-only server never
  // constructs the write handler; the writing operations were refused above.
  final readOps = FileReadOperations(
    workingDir: workingDir,
    allowedPaths: allowedPaths,
    readOnly: serverArgs.readOnly,
  );
  final writeOps = serverArgs.readOnly
      ? null
      : FileWriteOperations(workingDir: workingDir, allowedPaths: allowedPaths);

  try {
    switch (operation) {
      case 'list-content':
        return await readOps.listContent(path);
      case 'read-file':
        final startLine = lineArg(args, 'startLine');
        final endLine = lineArg(args, 'endLine');
        return await readOps.readFile(
          path,
          startLine: startLine,
          endLine: endLine,
        );
      case 'read-files':
        return await readOps.readFiles(path.split(','));
      case 'search-text':
        final pattern = args['pattern'] as String?;
        final filePattern = args['file-pattern'] as String?;
        final caseSensitive = args['case-sensitive'] as bool? ?? true;
        return await readOps.searchText(
          path,
          pattern,
          filePattern,
          caseSensitive,
        );
      case 'create-directory':
        return await writeOps!.createDirectory(path);
      case 'create-file':
        final content = args['content'] as String?;
        return await writeOps!.createFile(path, content);
      case 'edit-file':
        final content = args['content'] as String?;
        final startLine = lineArg(args, 'startLine');
        final endLine = lineArg(args, 'endLine');
        final insertAt = lineArg(args, 'insert_at');
        final overwrite = args['overwrite'] as bool? ?? false;
        return await writeOps!.editFile(
          path,
          content,
          startLine,
          endLine,
          insertAt: insertAt,
          overwrite: overwrite,
        );
      case 'extract':
        final destination = args['destination'] as String?;
        final startLine = lineArg(args, 'startLine');
        final endLine = lineArg(args, 'endLine');
        final insertAt = lineArg(args, 'insert_at');
        final removeFromSource = args['remove_from_source'] as bool? ?? true;
        return await writeOps!.extractLines(
          path,
          destination,
          startLine,
          endLine,
          insertAt,
          removeFromSource,
        );
      default:
        return validationError('operation', 'Unknown operation: $operation');
    }
  } catch (e, stackTrace) {
    return errorResult('filesystem:$operation', e, stackTrace, {
      'operation': operation,
      'path': path,
    });
  }
}
