import 'package:mcp_dart/mcp_dart.dart';

// Definition of the `git` MCP tool: description, input schema, operation
// list and the allowed arguments per operation. New operations are added
// here (description line, schema properties, allowed args) and dispatched
// in bin/git_mcp.dart. The description and the schema are built for the
// operations a server registers, so a server started with --read-only
// lists only its reading operations.

const _gitOperationLines = {
  'status': 'Show working tree status',
  'branch-create': 'Create a new branch and switch to it',
  'branch-list': 'List all branches',
  'branch-switch': 'Switch to a branch',
  'merge':
      "Merge a branch into the current branch (with worktree=<branch>: into that worktree's branch)",
  'add':
      'Stage files for commit (supports untracked files, use all=true for all changes)',
  'unstage':
      'Unstage files, keeping working tree changes (use all=true for all staged files)',
  'commit': 'Commit staged changes (supports SSH and GPG signing)',
  'stash': 'Stash current changes (use include_untracked=true for new files)',
  'stash-list': 'List all stashes',
  'stash-apply': 'Apply a stash',
  'stash-pop': 'Apply and remove a stash',
  'tag-create': 'Create a new tag',
  'tag-list': 'List all tags',
  'remote-list': 'List remotes with their fetch/push URLs',
  'worktree-list':
      'List worktrees with branch, HEAD and main/locked/prunable/broken/dirty flags (broken: git cannot run in that worktree; the listing explains how to fix it)',
  'worktree-create':
      "Create (or reuse) a worktree for a branch at <repo>/.worktrees/<branch-slug> (new branch from 'from', default HEAD)",
  'worktree-merge':
      'Merge a worktree branch into the base checked out in the main checkout: first merges the base into the branch inside the worktree (conflicts stay there), then a --no-ff merge in main that cannot conflict. abort=true aborts a conflicted sync.',
  'worktree-remove':
      'Remove a clean worktree under .worktrees/ (refuses uncommitted work; delete_branch=true also deletes the branch if fully merged)',
  'log': 'Show commit history',
  'diff':
      'Show changes (optionally compare branches/commits with target parameter)',
  'signing-status': 'Check SSH/GPG signing configuration and status',
};

/// Description of the `git` tool for the registered [operations].
///
/// With [readOnly] the description says the tool is read-only and leaves
/// out worktree targeting, which read-only mode does not offer.
String gitToolDescriptionFor(
  List<String> operations, {
  bool readOnly = false,
}) {
  final lines = [
    for (final op in operations) '- $op: ${_gitOperationLines[op]}',
  ].join('\n');
  if (readOnly) {
    return '''Read-only git operations: inspect history, changes, branches and configuration.

Operations:
$lines

Repository hooks, fsmonitor, external diff drivers and text conversion are never run.''';
  }
  return '''Git version control operations with SSH/GPG signing support.

Operations:
$lines

Worktrees: pass worktree=<branch> to status, add, unstage, commit, diff, log, merge, stash, stash-apply, stash-pop or tag-create to run them inside the worktree for that branch. A project_dir inside .worktrees/<slug> runs every operation in that worktree; branch-create and branch-switch are refused there (use worktree-create).''';
}

/// Description of the `git` tool shown to MCP clients (all operations).
final gitToolDescription = gitToolDescriptionFor(gitValidOperations);

/// Input schema of the `git` tool for the registered [operations]: only
/// the properties those operations take (no `worktree` with [readOnly]).
ToolInputSchema gitToolInputSchemaFor(
  List<String> operations, {
  bool readOnly = false,
}) {
  final properties = <String, JsonSchema>{
    'project_dir': JsonSchema.string(
      description:
          'Project directory path. Must match one of the registered --project-dir values. REQUIRED for all operations.',
    ),
    'operation': JsonSchema.string(
      description: 'The git operation to perform',
      enumValues: operations,
    ),
    'branch': JsonSchema.string(
      description:
          'Branch name (for branch-create, branch-switch, merge, worktree-create, worktree-merge, worktree-remove)',
    ),
    'from': JsonSchema.string(
      description:
          'Starting point for new branch (for branch-create, worktree-create). Default: current HEAD',
    ),
    'files': JsonSchema.array(
      items: JsonSchema.string(),
      description:
          'Files to stage or unstage (for add, unstage). Use ["."] for all files.',
    ),
    'all': JsonSchema.boolean(
      description:
          'For add: stage all changes including untracked files. For unstage: unstage all staged files. Default: false',
    ),
    'message': JsonSchema.string(
      description: 'Commit or stash message (for commit, stash, tag-create)',
    ),
    'sign': JsonSchema.string(
      description:
          'Signing method for commit: "auto" (default - uses SSH if available, else GPG if available, else none), "ssh", "gpg", or "none"',
      enumValues: ['auto', 'ssh', 'gpg', 'none'],
    ),
    'stash_index': JsonSchema.integer(
      description:
          'Stash index to apply (for stash-apply, stash-pop). Default: 0 (latest)',
    ),
    'tag': JsonSchema.string(description: 'Tag name (for tag-create)'),
    'annotated': JsonSchema.boolean(
      description:
          'Create an annotated tag with message (for tag-create). Default: false',
    ),
    'include_untracked': JsonSchema.boolean(
      description:
          'Include untracked files in stash (for stash). Default: false',
    ),
    'max_count': JsonSchema.integer(
      description: 'Maximum number of commits to show (for log). Default: 10',
    ),
    'target': JsonSchema.string(
      description:
          'Target for diff comparison (for diff). Supports branch name (e.g. "main"), commit range (e.g. "main..feature"), or commit hash. When omitted, shows staged and unstaged changes.',
    ),
    'worktree': JsonSchema.string(
      description:
          'Branch of a worktree created with worktree-create. Runs the operation inside that worktree (for status, add, unstage, commit, diff, log, merge, stash, stash-apply, stash-pop, tag-create). Not needed when project_dir is already inside .worktrees/<slug>. Responses start with [worktree <branch>: .worktrees/<slug>].',
    ),
    'into': JsonSchema.string(
      description:
          'Base branch for worktree-merge. Must be the branch checked out in the main checkout. Default: that branch',
    ),
    'abort': JsonSchema.boolean(
      description:
          'Abort an in-progress worktree-merge sync in the worktree (for worktree-merge). Default: false',
    ),
    'delete_branch': JsonSchema.boolean(
      description:
          'Also delete the branch after removing its worktree, only if fully merged (for worktree-remove). Default: false',
    ),
  };
  final used = {
    for (final op in operations)
      ...gitAllowedArgsFor(op, readOnly: readOnly),
  };
  properties.removeWhere((key, _) => !used.contains(key));
  return ToolInputSchema(properties: properties, required: ['project_dir']);
}

/// Input schema of the `git` tool (all operations).
final gitToolInputSchema = gitToolInputSchemaFor(gitValidOperations);

/// All operations accepted by the `git` tool (also the schema enum).
const gitValidOperations = [
  'status',
  'branch-create',
  'branch-list',
  'branch-switch',
  'merge',
  'add',
  'unstage',
  'commit',
  'stash',
  'stash-list',
  'stash-apply',
  'stash-pop',
  'tag-create',
  'tag-list',
  'remote-list',
  'worktree-list',
  'worktree-create',
  'worktree-merge',
  'worktree-remove',
  'log',
  'diff',
  'signing-status',
];

/// The operations registered with `--read-only`: the ones that only read.
const gitReadOnlyOperations = [
  'status',
  'branch-list',
  'stash-list',
  'tag-list',
  'remote-list',
  'worktree-list',
  'log',
  'diff',
  'signing-status',
];

const _commonGitArgs = {'project_dir', 'operation'};

/// Operations that accept the `worktree` argument (run inside a worktree).
///
/// `branch-create` and `branch-switch` are left out on purpose: they would
/// change the branch checked out in the worktree, and `.worktrees/<slug>`
/// must keep the branch it was created for.
const gitWorktreeTargetOperations = {
  'status',
  'merge',
  'add',
  'unstage',
  'commit',
  'stash',
  'stash-apply',
  'stash-pop',
  'tag-create',
  'diff',
  'log',
};

/// Recognized argument keys per operation, enforced via checkUnknownArgs.
final gitAllowedArgsByOperation = <String, Set<String>>{
  'status': {..._commonGitArgs, 'worktree'},
  'branch-create': {..._commonGitArgs, 'branch', 'from'},
  'branch-list': _commonGitArgs,
  'branch-switch': {..._commonGitArgs, 'branch'},
  'merge': {..._commonGitArgs, 'branch', 'worktree'},
  'add': {..._commonGitArgs, 'files', 'all', 'worktree'},
  'unstage': {..._commonGitArgs, 'files', 'all', 'worktree'},
  'commit': {..._commonGitArgs, 'message', 'sign', 'worktree'},
  'stash': {..._commonGitArgs, 'message', 'include_untracked', 'worktree'},
  'stash-list': _commonGitArgs,
  'stash-apply': {..._commonGitArgs, 'stash_index', 'worktree'},
  'stash-pop': {..._commonGitArgs, 'stash_index', 'worktree'},
  'tag-create': {
    ..._commonGitArgs,
    'tag',
    'message',
    'annotated',
    'worktree',
  },
  'tag-list': _commonGitArgs,
  'remote-list': _commonGitArgs,
  'worktree-list': _commonGitArgs,
  'worktree-create': {..._commonGitArgs, 'branch', 'from'},
  'worktree-merge': {..._commonGitArgs, 'branch', 'into', 'abort'},
  'worktree-remove': {..._commonGitArgs, 'branch', 'delete_branch'},
  'log': {..._commonGitArgs, 'max_count', 'worktree'},
  'diff': {..._commonGitArgs, 'target', 'worktree'},
  'signing-status': _commonGitArgs,
};

/// Recognized argument keys for [operation]. With [readOnly], `worktree`
/// is not accepted: a read-only server reads only the folder it was started
/// on, never a developer's other worktrees.
Set<String> gitAllowedArgsFor(String operation, {bool readOnly = false}) {
  final allowed = gitAllowedArgsByOperation[operation]!;
  return readOnly ? allowed.difference(const {'worktree'}) : allowed;
}