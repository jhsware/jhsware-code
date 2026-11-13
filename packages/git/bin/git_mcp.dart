import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:jhsware_code_git/git_mcp.dart';
import 'package:mcp_dart/mcp_dart.dart';

/// Git MCP Server
///
/// Provides Git operations for version control with path restrictions.
/// Supports SSH and GPG commit signing.
/// Allowed paths are resolved from jhsware_code.yaml (or the legacy
/// jhsware-code.yaml) per project.
///
/// Usage: `dart run bin/git_mcp.dart --project-dir=PATH1 [--project-dir=PATH2 ...]`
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

  // Detect available signing methods
  final signingInfo = await detectSigningCapabilities();

  logInfo('git', 'Git MCP Server starting...');
  logInfo('git', 'Project dirs: ${serverArgs.projectDirs.join(", ")}');
  logInfo(
    'git',
    'Signing: ${signingInfo.defaultMethod} (SSH: ${signingInfo.sshAvailable ? "available" : "not available"}, GPG: ${signingInfo.gpgAvailable ? "available" : "not available"})',
  );
  if (signingInfo.sshAgentSocket != null) {
    logInfo('git', 'SSH Agent: ${signingInfo.sshAgentSocket}');
  }

  final server = McpServer(
    Implementation(name: 'jhsware_code_git', version: '1.0.0'),
    options: McpServerOptions(
      capabilities: ServerCapabilities(tools: ServerCapabilitiesTools()),
    ),
  );

  // Register the git tool
  server.registerTool(
    'git',
    description: gitToolDescription,
    inputSchema: gitToolInputSchema,
    callback: (args, extra) => _handleGit(args, serverArgs, signingInfo),
  );

  final transport = StdioServerTransport();
  await server.connect(transport);
  logInfo('git', 'Git MCP Server running on stdio');
}

void _printUsage() {
  stderr.writeln(
    'Usage: git_mcp --project-dir=PATH1 [--project-dir=PATH2 ...]',
  );
  stderr.writeln('');
  stderr.writeln('Options:');
  stderr.writeln(
    '  --project-dir=PATH  Path to a project directory (required, can be repeated)',
  );
  stderr.writeln('  --help, -h          Show this help message');
  stderr.writeln('');
  stderr.writeln(
    'Allowed paths are resolved from jhsware_code.yaml (or legacy jhsware-code.yaml) in each project directory.',
  );
}

Future<CallToolResult> _handleGit(
  Map<String, dynamic> args,
  ServerArguments serverArgs,
  SigningInfo signingInfo,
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
  if (requireStringOneOf(operation, 'operation', gitValidOperations)
      case final error?) {
    return error;
  }

  // Reject unknown or misspelled arguments before dispatch — a silently
  // ignored argument would change the operation's behavior.
  if (checkUnknownArgs(args, operation!, gitAllowedArgsByOperation[operation]!)
      case final error?) {
    return error;
  }

  // Auto-detect git repository root by walking up from projectDir
  final gitRoot = findGitRoot(projectDir);

  // signing-status does not need a git repo
  if (gitRoot == null && operation != 'signing-status') {
    return validationError(
      'path',
      'No git repository found. Searched for a .git directory starting at '
          '"$projectDir" and walking up to the filesystem root without success. '
          'Run "git init" here or in a parent directory.',
    );
  }

  // Resolve allowed paths from ProjectConfigService
  var allowedPaths = ProjectConfigService.getAllowedPaths(projectDir, 'git');
  var workingDir = Directory(gitRoot ?? projectDir);
  var projectDirectory = Directory(projectDir);

  // worktree=<branch>: run the operation inside that worktree, with the
  // registered project's allowed paths remapped into it.
  WorktreeTarget? target;
  final worktree = args['worktree'];
  if (worktree != null) {
    if (worktree is! String || worktree.trim().isEmpty) {
      return validationError(
        'worktree',
        'worktree must be the branch name of a worktree. Use worktree-list '
            'or worktree-create.',
      );
    }
    final resolved = await resolveWorktreeTarget(
      gitRoot: gitRoot!,
      projectDir: projectDir,
      allowedPaths: allowedPaths,
      branch: worktree,
    );
    if (resolved.error case final error?) {
      return validationError('worktree', error);
    }
    target = resolved.target!;
    workingDir = target.workingDir;
    projectDirectory = target.projectDir;
    allowedPaths = target.allowedPaths;
  }

  // Create operation handlers for this project
  final ops = (
    git: GitOperations(
      workingDir: workingDir,
      projectDir: projectDirectory,
      allowedPaths: allowedPaths,
    ),
    staging: StagingOperations(
      workingDir: workingDir,
      projectDir: projectDirectory,
      allowedPaths: allowedPaths,
    ),
    commit: CommitOperations(workingDir: workingDir, signingInfo: signingInfo),
    worktree: WorktreeOperations(
      workingDir: workingDir,
      projectDir: projectDirectory,
      allowedPaths: allowedPaths,
    ),
  );

  CallToolResult result;
  try {
    // Awaited so git failures (e.g. StateError) reach the catch below.
    result = await _dispatch(operation, args, ops, workingDir, signingInfo);
  } catch (e, stackTrace) {
    result = errorResult('git:$operation', e, stackTrace, {
      'operation': operation,
      if (target != null) 'worktree': target.branch,
    });
  }
  return target == null
      ? result
      : prefixResult(result, worktreeResultLine(target));
}

Future<CallToolResult> _dispatch(
  String operation,
  Map<String, dynamic> args,
  ({
    GitOperations git,
    StagingOperations staging,
    CommitOperations commit,
    WorktreeOperations worktree,
  })
  ops,
  Directory workingDir,
  SigningInfo signingInfo,
) async {
  switch (operation) {
    case 'status':
      return ops.git.status();
    case 'branch-create':
      return ops.git.branchCreate(
        args['branch'] as String?,
        args['from'] as String?,
      );
    case 'branch-list':
      return ops.git.branchList();
    case 'branch-switch':
      return ops.git.branchSwitch(args['branch'] as String?);
    case 'merge':
      return ops.git.merge(args['branch'] as String?);
    case 'add':
      return ops.staging.add(
        getFilesArg(args),
        all: args['all'] as bool? ?? false,
      );
    case 'unstage':
      return ops.staging.unstage(
        getFilesArg(args),
        all: args['all'] as bool? ?? false,
      );
    case 'commit':
      return ops.commit.commit(
        args['message'] as String?,
        sign: args['sign'] as String? ?? 'auto',
      );
    case 'stash':
      return ops.commit.stash(
        args['message'] as String?,
        includeUntracked: args['include_untracked'] as bool? ?? false,
      );
    case 'stash-list':
      return ops.commit.stashList();
    case 'stash-apply':
      return ops.commit.stashApply(
        (args['stash_index'] as num?)?.toInt() ?? 0,
        pop: false,
      );
    case 'stash-pop':
      return ops.commit.stashApply(
        (args['stash_index'] as num?)?.toInt() ?? 0,
        pop: true,
      );
    case 'tag-create':
      return ops.git.tagCreate(
        args['tag'] as String?,
        args['message'] as String?,
        args['annotated'] as bool? ?? false,
      );
    case 'tag-list':
      return ops.git.tagList();
    case 'remote-list':
      return ops.git.remoteList();
    case 'worktree-list':
      return ops.worktree.worktreeList();
    case 'worktree-create':
      return ops.worktree.worktreeCreate(
        args['branch'] as String?,
        args['from'] as String?,
      );
    case 'worktree-merge':
      // worktree-merge does not accept `worktree`, so workingDir is the
      // session's git root.
      return worktreeMerge(
        gitRoot: workingDir,
        branch: args['branch'] as String?,
        into: args['into'] as String?,
        abort: args['abort'] as bool? ?? false,
      );
    case 'worktree-remove':
      // worktree-remove does not accept `worktree`, so the worktree ops
      // carry the session's resolved project_dir (the "session runs in this
      // worktree" guard depends on it).
      return ops.worktree.worktreeRemove(
        args['branch'] as String?,
        deleteBranch: args['delete_branch'] as bool? ?? false,
      );
    case 'log':
      return ops.git.log((args['max_count'] as num?)?.toInt() ?? 10);
    case 'diff':
      return ops.git.diff(target: args['target'] as String?);
    case 'signing-status':
      return signingStatus(workingDir, signingInfo);
    default:
      return validationError('operation', 'Unknown operation: $operation');
  }
}
