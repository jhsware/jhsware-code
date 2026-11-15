import 'package:mcp_dart/mcp_dart.dart';

// Definition of the `planner` MCP tool: description, input schema and
// operation list. The schema mirrors the local planner MCP exactly so agent
// prompts and skills need no changes. New operations are added here
// (description line, schema properties, operation list) and dispatched in
// dispatchPlanner (tool.dart).

/// Description of the `planner` tool shown to MCP clients.
const plannerToolDescription =
    '''Task and step management for AI-assisted development (remote: backed by planner_server).

Operations:
- list-projects: List all registered project directories with their short names. Takes no arguments. Returns project_dir (full path) and project_name (basename) for each.
- create-project: Create/register a project from a local files folder path on the server. Requires: local_path. Optional: name. Idempotent/additive; does not require project_dir. Refuses paths inside .worktrees/<slug> (git worktrees); use the main checkout's project_dir there.
- get-project-instructions: Read project instructions from AGENTS.md
- add-task: Create a new task
- show-task: Show task details with list of steps and linked backlog items. Requires: id.
- update-task: Update task properties
- show-task-memory: Show task memory/notes
- update-task-memory: Update task memory/notes
- list-tasks: List all tasks (optional filter: status). Pagination: start_at (default 0), limit (default 30, max 100).
- add-step: Add a step to a task. Use sub_task_id to link the step to a sub-task (parent task pattern).
- show-step: Show step details
- update-step: Update step properties
- get-subtask-prompt: Get the sub-task details for a step in a parent task. Requires: id (step ID).
- add-item: Create a backlog item. Requires: title. Optional: details, type, status.
- show-item: Show item details with edit history, linked tasks and slates. Requires: id.
- update-item: Update item fields. Requires: id.
- list-items: List items with filters. Optional: search_query, type, status, backlog_only. Pagination: start_at, limit.
- add-slate: Create a slate. Requires: title. Optional: notes, status, release_date.
- show-slate: Show slate with its items. Requires: id.
- update-slate: Update slate fields. Requires: id.
- list-slates: List slates. Optional: status. Pagination: start_at, limit.
- add-item-to-slate: Assign item to slate. Requires: release_id, item_id.
- remove-item-from-slate: Remove item from slate. Requires: release_id, item_id.
- add-item-to-task: Link a backlog item to a task. Requires: task_id, item_id.
- remove-item-from-task: Unlink a backlog item from a task. Requires: task_id, item_id.
- log-commit: Log a git commit to the timeline. Requires: commit_hash, branch, task_id. Optional: step_id, message.
- log-merge: Log a git branch merge. Requires: commit_hash, source_branch, target_branch, task_id.
- get-timeline: Get recent activity timeline (optional: limit, entity_type, before, after)
- get-audit-trail: Get detailed change history for an entity (requires: entity_type, id)

Task statuses: backlog, todo, draft, started, canceled, done, merged
Step statuses: todo, started, canceled, done
Item types: feature, improvement, bug, change, investigation
Item statuses: open, closed, archived
Slate statuses: draft, todo, started, done, released

Parent task pattern: Prefix parent task title with "Parent:". Each step references a sub-task via sub_task_id. Use get-subtask-prompt to fetch the sub-task details for a step.''';

/// Input schema of the `planner` tool.
final plannerToolInputSchema = ToolInputSchema(
  properties: {
    'project_dir': JsonSchema.string(
      description:
          'Project directory path. Must match one of the registered --project-dir values. Required for every operation EXCEPT list-projects and create-project.',
    ),
    'operation': JsonSchema.string(
      description: 'The operation to perform',
      enumValues: validOperations,
    ),
    'local_path': JsonSchema.string(
      description:
          'Absolute path to the project local files folder (create-project).',
    ),
    'name': JsonSchema.string(
      description:
          'Optional project name (create-project); defaults to folder basename.',
    ),
    'id': JsonSchema.string(
      description: 'Task or step ID (for show/update/audit-trail)',
    ),
    'task_id': JsonSchema.string(
      description: 'Parent task ID (for add-step, log-commit, log-merge)',
    ),
    'title': JsonSchema.string(description: 'Title for task or step'),
    'details': JsonSchema.string(
      description: 'Detailed description for task or step',
    ),
    'sub_task_id': JsonSchema.string(
      description: 'Optional reference to another task ID (sub-task).',
    ),
    'status': JsonSchema.string(
      description:
          'Status for tasks/steps/items/slates. Also used for list filters.',
      enumValues: [
        'backlog',
        'todo',
        'draft',
        'started',
        'canceled',
        'done',
        'merged',
        'open',
        'closed',
        'archived',
        'released',
      ],
    ),
    'memory': JsonSchema.string(description: 'Memory/notes content for task'),
    'entity_type': JsonSchema.string(
      description: "Entity type: 'task', 'step', 'item', or 'slate'",
      enumValues: ['task', 'step', 'item', 'slate'],
    ),
    'limit': JsonSchema.integer(description: 'Maximum entries to return.'),
    'start_at': JsonSchema.integer(
      description: 'Zero-based offset for list ops.',
    ),
    'before': JsonSchema.string(
      description: 'Return entries before this ISO datetime (get-timeline)',
    ),
    'after': JsonSchema.string(
      description: 'Return entries after this ISO datetime (get-timeline)',
    ),
    'commit_hash': JsonSchema.string(
      description: 'Git commit hash (log-commit/merge)',
    ),
    'branch': JsonSchema.string(description: 'Git branch name (log-commit)'),
    'source_branch': JsonSchema.string(
      description: 'Source branch (log-merge)',
    ),
    'target_branch': JsonSchema.string(
      description: 'Target branch (log-merge)',
    ),
    'message': JsonSchema.string(description: 'Commit message (log-commit)'),
    'step_id': JsonSchema.string(description: 'Step ID (log-commit)'),
    'type': JsonSchema.string(
      description: 'Item type',
      enumValues: ['feature', 'improvement', 'bug', 'change', 'investigation'],
    ),
    'notes': JsonSchema.string(description: 'Slate notes (markdown)'),
    'search_query': JsonSchema.string(
      description: 'Search query for list-items',
    ),
    'release_id': JsonSchema.string(
      description: 'Slate ID (for add/remove-item-to/from-slate)',
    ),
    'item_id': JsonSchema.string(description: 'Item ID (for linkage ops)'),
    'release_date': JsonSchema.string(
      description: 'Target slate date in ISO 8601 (add/update-slate)',
    ),
    'backlog_only': JsonSchema.boolean(
      description: 'list-items: only items not in any slate',
    ),
  },
  required: [],
);

/// All operations accepted by the `planner` tool (also the schema enum).
const validOperations = [
  'list-projects',
  'create-project',
  'get-project-instructions',
  'add-task',
  'show-task',
  'update-task',
  'show-task-memory',
  'update-task-memory',
  'list-tasks',
  'add-step',
  'show-step',
  'update-step',
  'get-subtask-prompt',
  'add-item',
  'show-item',
  'update-item',
  'list-items',
  'add-slate',
  'show-slate',
  'update-slate',
  'list-slates',
  'add-item-to-slate',
  'remove-item-from-slate',
  'add-item-to-task',
  'remove-item-from-task',
  'log-commit',
  'log-merge',
  'get-timeline',
  'get-audit-trail',
];
