import 'package:jhsware_code_shared_libs/shared_libs.dart'
    show
        checkUnknownArgs,
        requireOneOf,
        requireString,
        requireStringOneOf,
        resolveProjectDirAlias,
        stripWorktreeInfix,
        textResult;
import 'package:mcp_dart/mcp_dart.dart';

import 'api_client.dart';
import 'config.dart';
import 'formatting.dart';
import 'tool_definition.dart';

/// Register the `architect` tool (external-architect-mcp §4).
void registerArchitectTool(
  McpServer server,
  ArchitectConfig config,
  ArchitectApiClient client,
) {
  server.registerTool(
    architectToolName,
    description: architectToolDescription,
    inputSchema: architectToolInputSchema,
    callback: (args, extra) => dispatchArchitect(args, client, config),
  );
}

/// Arguments that must be present (non-empty) per operation.
const _requiredArgs = {
  'get-document': ['document'],
  'get-target': ['target'],
  'send-message': ['category', 'subject', 'body'],
  'draft-document': ['kind', 'title', 'body'],
  'message-status': ['message'],
};

/// The largest page the server serves; a larger `limit` is lowered to it.
const _maxLimit = 100;

/// Dispatch one `architect` operation. Exposed for tests; the registered
/// tool callback delegates here.
///
/// Every answer is text. A result starts with `Project dir: <dir>` and a
/// blank line; a failure is one line, `Error: <message>` (§5).
Future<CallToolResult> dispatchArchitect(
  Map<String, dynamic> args,
  ArchitectApiClient client,
  ArchitectConfig config,
) async {
  final operation = args['operation'] is String
      ? args['operation'] as String
      : null;
  // A missing Architect must not break a session: one clear answer (O-D6).
  if (!config.isConfigured && operation != 'list-projects') {
    return textResult(architectNotConfigured);
  }
  if (requireStringOneOf(operation, 'operation', architectOperations)
      case final error?) {
    return error;
  }
  final op = operation!;
  if (checkUnknownArgs(args, op, architectAllowedArgsByOperation[op]!)
      case final error?) {
    return error;
  }
  if (op == 'list-projects') return textResult(config.projectDirs.join('\n'));

  final requested = _string(args, 'project_dir');
  if (requested == null) return textResult('Error: project_dir is required');
  final projectDir = resolveProjectDirAlias(requested, config.projectDirs);
  if (projectDir == null) {
    return textResult(_unknownProjectDir(requested, config));
  }
  // The server knows the main checkout: a worktree of it is sent as that.
  final dir = stripWorktreeInfix(projectDir) ?? projectDir;

  for (final key in _requiredArgs[op] ?? const <String>[]) {
    if (requireString(_string(args, key), key) case final error?) return error;
  }
  if (requireOneOf(
        _string(args, 'category'),
        'category',
        architectMessageCategories,
      )
      case final error?) {
    return error;
  }
  // `kind` is also list-documents' optional filter, which the server checks.
  if (op == 'draft-document') {
    final kind = _string(args, 'kind');
    if (requireOneOf(kind, 'kind', architectDocumentKinds) case final error?) {
      return error;
    }
  }

  try {
    final text = await _call(op, args, dir, client);
    return textResult('Project dir: $projectDir\n\n$text');
  } catch (e) {
    return textResult(
      architectErrorLine(e, operation: op, serverUrl: config.serverUrl),
    );
  }
}

Future<String> _call(
  String op,
  Map<String, dynamic> args,
  String dir,
  ArchitectApiClient client,
) async {
  String? s(String key) => _string(args, key);
  final startAt = _int(args['start_at']);
  final limit = _int(args['limit'])?.clamp(1, _maxLimit);
  return switch (op) {
    'get-brief' => await client.brief(
      dir,
      depth: s('depth'),
      lang: s('lang'),
      fw: s('fw'),
    ),
    'get-project' => formatProject(
      await client.project(dir: dir, project: s('project')),
    ),
    'list-documents' => formatDocuments(
      await client.documents(
        dir: args['all'] == true ? null : dir,
        kind: s('kind'),
        tag: s('tag'),
        startAt: startAt,
        limit: limit,
      ),
    ),
    'get-document' => await client.document(s('document')!.trim()),
    'list-targets' => formatTargets(
      await client.targets(dir, startAt: startAt, limit: limit),
    ),
    'get-target' => formatTarget(await client.target(s('target')!.trim())),
    'send-message' => formatSent(
      await client.sendMessage(
        dir,
        category: s('category')!,
        subject: s('subject')!,
        body: s('body')!,
        refs: _refs(args['refs']),
      ),
    ),
    'draft-document' => formatDrafted(
      await client.draftDocument(
        dir,
        kind: s('kind')!,
        title: s('title')!,
        summary: s('summary'),
        body: s('body')!,
        langs: _tags(args['langs']),
        fws: _tags(args['fws']),
      ),
    ),
    'message-status' => formatMessageStatus(
      await client.messageStatus(s('message')!.trim()),
    ),
    _ => throw StateError('unhandled operation $op'),
  };
}

String _unknownProjectDir(String requested, ArchitectConfig config) {
  final message =
      'Error: project_dir must be one of: ${config.projectDirs.join(', ')}';
  if (stripWorktreeInfix(requested) == null) return message;
  return "$message This is a git worktree path: pass the main checkout's "
      'project_dir.';
}

/// A non-empty string argument, or null.
String? _string(Map<String, dynamic> args, String key) {
  final value = args[key];
  return value is String && value.trim().isNotEmpty ? value : null;
}

/// A non-negative whole number, or null.
int? _int(Object? value) {
  final n = switch (value) {
    final num n => n.toInt(),
    final String s => int.tryParse(s.trim()),
    _ => null,
  };
  return n == null || n < 0 ? null : n;
}

/// `refs` as codes: a list of strings, or one string of codes separated by
/// commas or spaces.
List<String>? _refs(Object? value) {
  final raw = switch (value) {
    final List<dynamic> list => list.whereType<String>(),
    final String s => s.split(RegExp(r'[,\s]+')),
    _ => const <String>[],
  };
  final codes = [
    for (final code in raw)
      if (code.trim().isNotEmpty) code.trim(),
  ];
  return codes.isEmpty ? null : codes;
}

/// `langs` or `fws`: one string of tags separated by commas becomes a
/// list; anything else goes to the server as it is, whose error says what
/// is wrong, so that a tag is never dropped without a word. Null for none.
Object? _tags(Object? value) {
  final tags = value is String
      ? [
          for (final tag in value.split(','))
            if (tag.trim().isNotEmpty) tag.trim(),
        ]
      : value;
  return tags is List && tags.isEmpty ? null : tags;
}
