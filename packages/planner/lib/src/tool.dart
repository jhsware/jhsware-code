import 'dart:convert';

import 'package:jhsware_code_shared_libs/shared_libs.dart'
    show resolveProjectDirAlias, stripWorktreeInfix;
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;

import 'api_client.dart';
import 'config.dart';
import 'tool_definition.dart';

CallToolResult _json(Map<String, dynamic> data) => CallToolResult.fromContent([
  TextContent(text: const JsonEncoder.withIndent('  ').convert(data)),
]);

CallToolResult _text(String text) =>
    CallToolResult.fromContent([TextContent(text: text)]);

/// Register the `planner` tool. The schema mirrors the local planner MCP
/// exactly so agent prompts and skills need no changes.
void registerPlannerTool(
  McpServer server,
  PlannerApiClient client,
  PlannerConfig config,
) {
  server.registerTool(
    'planner',
    description: plannerToolDescription,
    inputSchema: plannerToolInputSchema,
    callback: (args, extra) => dispatchPlanner(args, client, config),
  );
}

/// Dispatch a single planner operation to planner_server. Exposed for testing;
/// the registered tool callback delegates here.
Future<CallToolResult> dispatchPlanner(
  Map<String, dynamic> args,
  PlannerApiClient client,
  PlannerConfig config,
) async {
  final operation = args['operation'] as String?;
  if (operation == null || !validOperations.contains(operation)) {
    return _text(
      'Error: operation must be one of: ${validOperations.join(', ')}',
    );
  }

  if (operation == 'list-projects') {
    final projects = config.projectDirs
        .map((d) => {'project_dir': d, 'project_name': p.basename(d)})
        .toList();
    return _json({'projects': projects, 'count': projects.length});
  }

  if (operation == 'create-project') {
    final localPath = (args['local_path'] as String?)?.trim();
    if (localPath == null || localPath.isEmpty) {
      return _text('Error: local_path is required');
    }
    // Planner data belongs to the main checkout: refuse to register a
    // project for a git worktree folder (`<root>/.worktrees/<slug>[/<rest>]`).
    // No request is sent to planner_server.
    final mainCheckout = stripWorktreeInfix(localPath);
    if (mainCheckout != null) {
      return _text(
        'Error: local_path is inside a git worktree ($localPath). '
        'Planner projects belong to the main checkout ($mainCheckout); '
        "use that project's project_dir instead of creating a new project.",
      );
    }
    try {
      final name = args['name'] as String?;
      final body = {
        'local_path': localPath,
        if (name != null && name.isNotEmpty) 'name': name,
      };
      return _json(await client.requestJson('POST', '/projects', body: body));
    } on PlannerHttpException catch (e) {
      return _text('Error: ${e.message}');
    } catch (e) {
      return _text('Error: $e');
    }
  }
  final requestedDir = args['project_dir'] as String?;
  if (requestedDir == null || requestedDir.isEmpty) {
    return _text('Error: project_dir is required');
  }
  // Worktree aliases are accepted: a provisioned worktree path
  // (`<repo>/.worktrees/<slug>`) resolves to its registered repository
  // (see resolveProjectDirAlias).
  final projectDir = resolveProjectDirAlias(requestedDir, config.projectDirs);
  if (projectDir == null) {
    final message =
        'Error: project_dir must be one of: ${config.projectDirs.join(', ')}';
    // An agent in a worktree session must use the main checkout's
    // project_dir, not register a new planner project for the worktree.
    if (stripWorktreeInfix(requestedDir) != null) {
      return _text(
        "$message This is a git worktree path: pass the main checkout's "
        'project_dir. Do not create a planner project for a worktree.',
      );
    }
    return _text(message);
  }
  final proj = Uri.encodeComponent(p.basename(projectDir));

  String? s(String k) => args[k] as String?;
  int? intArg(String k) {
    final v = args[k];
    if (v is int) return v;
    if (v is String) return int.tryParse(v);
    return null;
  }

  Map<String, dynamic> pick(List<String> keys) => {
    for (final k in keys)
      if (args.containsKey(k) && args[k] != null) k: args[k],
  };

  String query(Map<String, String?> params) {
    final entries = params.entries
        .where((e) => e.value != null && e.value!.isNotEmpty)
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value!)}')
        .toList();
    return entries.isEmpty ? '' : '?${entries.join('&')}';
  }

  try {
    switch (operation) {
      case 'get-project-instructions':
        final r = await client.requestJson(
          'GET',
          '/projects/$proj/instructions',
        );
        final content = (r['instructions'] as String?) ?? '';
        return _text(
          'Project dir: $projectDir\n\n'
          '${content.isEmpty ? 'No project instructions found.' : content}',
        );

      case 'add-task':
        return _inject(
          await client.requestJson(
            'POST',
            '/projects/$proj/tasks',
            body: pick(['title', 'details', 'status', 'memory']),
          ),
          projectDir,
        );

      case 'show-task':
        return _inject(
          await client.requestJson('GET', '/projects/$proj/tasks/${_id(args)}'),
          projectDir,
        );

      case 'update-task':
        return _inject(
          await client.requestJson(
            'PATCH',
            '/projects/$proj/tasks/${_id(args)}',
            body: pick(['title', 'details', 'status']),
          ),
          projectDir,
        );

      case 'show-task-memory':
        return _inject(
          await client.requestJson(
            'GET',
            '/projects/$proj/tasks/${_id(args)}/memory',
          ),
          projectDir,
        );

      case 'update-task-memory':
        return _inject(
          await client.requestJson(
            'PUT',
            '/projects/$proj/tasks/${_id(args)}/memory',
            body: {'memory': s('memory')},
          ),
          projectDir,
        );

      case 'list-tasks':
        return _inject(
          await client.requestJson(
            'GET',
            '/projects/$proj/tasks${query({'status': s('status'), 'start_at': intArg('start_at')?.toString(), 'limit': intArg('limit')?.toString()})}',
          ),
          projectDir,
        );

      case 'add-step':
        final taskId = requireArg(args, 'task_id');
        if (taskId == null) return _text('Error: task_id is required');
        return _inject(
          await client.requestJson(
            'POST',
            '/projects/$proj/tasks/$taskId/steps',
            body: pick(['title', 'details', 'sub_task_id', 'status']),
          ),
          projectDir,
        );

      case 'show-step':
        return _inject(
          await client.requestJson('GET', '/projects/$proj/steps/${_id(args)}'),
          projectDir,
        );

      case 'update-step':
        return _inject(
          await client.requestJson(
            'PATCH',
            '/projects/$proj/steps/${_id(args)}',
            body: pick(['title', 'details', 'status', 'sub_task_id']),
          ),
          projectDir,
        );

      case 'get-subtask-prompt':
        final text = await client.requestText(
          'GET',
          '/projects/$proj/steps/${_id(args)}/subtask-prompt',
        );
        return _text('Project dir: $projectDir\n\n$text');

      case 'add-item':
        return _inject(
          await client.requestJson(
            'POST',
            '/projects/$proj/items',
            body: pick(['title', 'details', 'type', 'status']),
          ),
          projectDir,
        );

      case 'show-item':
        return _inject(
          await client.requestJson('GET', '/projects/$proj/items/${_id(args)}'),
          projectDir,
        );

      case 'update-item':
        return _inject(
          await client.requestJson(
            'PATCH',
            '/projects/$proj/items/${_id(args)}',
            body: pick(['title', 'details', 'type', 'status']),
          ),
          projectDir,
        );

      case 'list-items':
        return _inject(
          await client.requestJson(
            'GET',
            '/projects/$proj/items${query({'search_query': s('search_query'), 'type': s('type'), 'status': s('status'), 'backlog_only': args['backlog_only'] == true ? 'true' : null, 'start_at': intArg('start_at')?.toString(), 'limit': intArg('limit')?.toString()})}',
          ),
          projectDir,
        );

      case 'add-slate':
        return _inject(
          await client.requestJson(
            'POST',
            '/projects/$proj/slates',
            body: pick(['title', 'notes', 'status', 'release_date']),
          ),
          projectDir,
        );

      case 'show-slate':
        return _inject(
          await client.requestJson(
            'GET',
            '/projects/$proj/slates/${_id(args)}',
          ),
          projectDir,
        );

      case 'update-slate':
        return _inject(
          await client.requestJson(
            'PATCH',
            '/projects/$proj/slates/${_id(args)}',
            body: pick(['title', 'notes', 'status', 'release_date']),
          ),
          projectDir,
        );

      case 'list-slates':
        return _inject(
          await client.requestJson(
            'GET',
            '/projects/$proj/slates${query({'status': s('status'), 'start_at': intArg('start_at')?.toString(), 'limit': intArg('limit')?.toString()})}',
          ),
          projectDir,
        );

      case 'add-item-to-slate':
        final slateId = requireArg(args, 'release_id');
        final itemId = requireArg(args, 'item_id');
        if (slateId == null || itemId == null) {
          return _text('Error: release_id and item_id are required');
        }
        return _inject(
          await client.requestJson(
            'PUT',
            '/projects/$proj/slates/$slateId/items/$itemId',
          ),
          projectDir,
        );

      case 'remove-item-from-slate':
        final slateId = requireArg(args, 'release_id');
        final itemId = requireArg(args, 'item_id');
        if (slateId == null || itemId == null) {
          return _text('Error: release_id and item_id are required');
        }
        return _inject(
          await client.requestJson(
            'DELETE',
            '/projects/$proj/slates/$slateId/items/$itemId',
          ),
          projectDir,
        );

      case 'add-item-to-task':
        final taskId = requireArg(args, 'task_id');
        final itemId = requireArg(args, 'item_id');
        if (taskId == null || itemId == null) {
          return _text('Error: task_id and item_id are required');
        }
        return _inject(
          await client.requestJson(
            'PUT',
            '/projects/$proj/tasks/$taskId/items/$itemId',
          ),
          projectDir,
        );

      case 'remove-item-from-task':
        final taskId = requireArg(args, 'task_id');
        final itemId = requireArg(args, 'item_id');
        if (taskId == null || itemId == null) {
          return _text('Error: task_id and item_id are required');
        }
        return _inject(
          await client.requestJson(
            'DELETE',
            '/projects/$proj/tasks/$taskId/items/$itemId',
          ),
          projectDir,
        );

      case 'log-commit':
        return _inject(
          await client.requestJson(
            'POST',
            '/projects/$proj/timeline/commit',
            body: pick([
              'commit_hash',
              'branch',
              'task_id',
              'step_id',
              'message',
            ]),
          ),
          projectDir,
        );

      case 'log-merge':
        return _inject(
          await client.requestJson(
            'POST',
            '/projects/$proj/timeline/merge',
            body: pick([
              'commit_hash',
              'source_branch',
              'target_branch',
              'task_id',
            ]),
          ),
          projectDir,
        );

      case 'get-timeline':
        return _inject(
          await client.requestJson(
            'GET',
            '/projects/$proj/timeline${query({'limit': intArg('limit')?.toString(), 'entity_type': s('entity_type'), 'before': s('before'), 'after': s('after')})}',
          ),
          projectDir,
        );

      case 'get-audit-trail':
        final entityType = requireArg(args, 'entity_type');
        final id = requireArg(args, 'id');
        if (entityType == null || id == null) {
          return _text('Error: entity_type and id are required');
        }
        return _inject(
          await client.requestJson(
            'GET',
            '/projects/$proj/audit/$entityType/$id${query({'limit': intArg('limit')?.toString()})}',
          ),
          projectDir,
        );

      default:
        return _text('Error: unknown operation: $operation');
    }
  } on PlannerHttpException catch (e) {
    return _text('Error: ${e.message}');
  } catch (e) {
    return _text('Error: $e');
  }
}

String _id(Map<String, dynamic> args) =>
    Uri.encodeComponent((args['id'] as String?) ?? '');

String? requireArg(Map<String, dynamic> args, String key) {
  final v = args[key];
  if (v is String && v.isNotEmpty) return Uri.encodeComponent(v);
  return null;
}

/// Inject `project_dir` at the top of the JSON result, mirroring the local MCP.
CallToolResult _inject(Map<String, dynamic> data, String projectDir) =>
    _json({'project_dir': projectDir, ...data});
