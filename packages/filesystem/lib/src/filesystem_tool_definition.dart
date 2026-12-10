import 'package:mcp_dart/mcp_dart.dart';

// Definition of the `filesystem` MCP tool: description, input schema,
// operation list and the allowed arguments per operation. The description
// and the schema are built for the operations a server registers, so a
// server started with --read-only lists only its reading operations.
// Operations are dispatched in bin/filesystem_mcp.dart.

/// All operations of the `filesystem` tool.
const filesystemValidOperations = [
  'list-content',
  'read-file',
  'read-files',
  'search-text',
  'create-directory',
  'create-file',
  'edit-file',
  'extract',
];

/// The operations registered with `--read-only`.
const filesystemReadOnlyOperations = [
  'list-content',
  'read-file',
  'read-files',
  'search-text',
];

const _commonArgs = {'project_dir', 'operation', 'path'};
const _lineArgs = {'startLine', 'start_line', 'endLine', 'end_line'};
const _insertArgs = {'insert_at', 'insertAt'};

/// Recognized argument keys per operation, enforced via checkUnknownArgs.
final filesystemAllowedArgsByOperation = <String, Set<String>>{
  'list-content': _commonArgs,
  'read-file': {..._commonArgs, ..._lineArgs},
  'read-files': _commonArgs,
  'search-text': {..._commonArgs, 'pattern', 'file-pattern', 'case-sensitive'},
  'create-directory': _commonArgs,
  'create-file': {..._commonArgs, 'content'},
  'edit-file': {
    ..._commonArgs,
    'content',
    ..._lineArgs,
    ..._insertArgs,
    'overwrite',
  },
  'extract': {
    ..._commonArgs,
    'destination',
    ..._lineArgs,
    ..._insertArgs,
    'remove_from_source',
  },
};

const _operationLines = {
  'list-content': 'Recursively list files and directories',
  'read-file':
      'Read a single file with line numbers (supports startLine/endLine for partial reads)',
  'read-files': 'Read multiple files (comma-separated paths)',
  'search-text': 'Search for text pattern (regex) in files',
  'create-directory': 'Create a new directory',
  'create-file': 'Create a new file with content',
  'edit-file':
      'Edit file content. Insert with insert_at (or startLine without endLine); replace with startLine+endLine (edit complete blocks including any closing statement/line to avoid double entries); overwriting the ENTIRE file requires omitting line params AND passing overwrite:true. Snake_case aliases (start_line/end_line) are accepted',
  'extract':
      'Extract lines from one file and insert into another (cut/copy refactoring without passing content to LLM)',
};

const _unknownArgsNote =
    'Unknown or misspelled arguments are rejected with a validation error listing the recognized arguments for the operation.';

/// Description of the `filesystem` tool for the registered [operations].
String filesystemToolDescription(
  List<String> operations, {
  bool readOnly = false,
}) {
  final lines = [for (final op in operations) '- $op: ${_operationLines[op]}'];
  if (readOnly) {
    return '''Read-only file system operations: list, read and search files.

Operations:
${lines.join('\n')}

Paths are relative to project_dir. Dot-paths such as .github/ or .env are readable; .git and .worktrees are not. Symbolic links that lead outside the project (or its allowed paths) are not followed.

$_unknownArgsNote''';
  }
  return '''File system operations for reading and editing files.

Operations:
${lines.join('\n')}

Git worktrees: address files in a worktree created by the git tool as .worktrees/<branch-slug>/<path> (same allowed paths as the main checkout; .worktrees and its direct sub-folders are managed by the git tool only). A project_dir inside .worktrees/<branch-slug> works in that worktree instead: paths are then relative to it, and .worktrees paths are refused.

$_unknownArgsNote''';
}

/// Input schema of the `filesystem` tool for the registered [operations]:
/// only the properties those operations take.
ToolInputSchema filesystemToolInputSchema(
  List<String> operations, {
  bool readOnly = false,
}) {
  final properties = <String, JsonSchema>{
    'project_dir': JsonSchema.string(
      description:
          'Project directory path. Must match one of the registered --project-dir values. REQUIRED for all operations.',
    ),
    'operation': JsonSchema.string(
      description: 'The operation to perform',
      enumValues: operations,
    ),
    'path': JsonSchema.string(
      description:
          'Relative path to file or directory (comma-separated for read-files)',
    ),
    'content': JsonSchema.string(
      description: 'Content for create-file or edit-file operations',
    ),
    'pattern': JsonSchema.string(
      description: 'Regex pattern for search-text operation',
    ),
    'file-pattern': JsonSchema.string(
      description:
          'Glob pattern to filter files (e.g., "*.dart"). Default: all files',
    ),
    'case-sensitive': JsonSchema.boolean(
      description: 'Whether search is case-sensitive. Default: true',
    ),
    'startLine': JsonSchema.integer(
      description: readOnly
          ? '''Starting line number for read-file (1-indexed, alias: start_line).
- If not provided: reads entire file
- If provided without endLine: reads from startLine to end of file
- If provided with endLine: reads lines startLine to endLine'''
          : '''Starting line number (1-indexed, alias: start_line). Used by read-file and edit-file.
For read-file:
- If not provided: reads entire file
- If provided without endLine: reads from startLine to end of file
- If provided with endLine: reads lines startLine to endLine
For edit-file:
- If not provided (and no insert_at): whole-file overwrite — requires overwrite:true
- If provided without endLine: inserts at this line
- If provided with endLine: replaces lines startLine to endLine''',
    ),
    'endLine': JsonSchema.integer(
      description: readOnly
          ? 'Ending line number for read-file (1-indexed, inclusive, alias: end_line).'
          : 'Ending line number (1-indexed, inclusive, alias: end_line). Used by read-file and edit-file.',
    ),
    'destination': JsonSchema.string(
      description:
          'Destination file path for extract operation (relative path)',
    ),
    'insert_at': JsonSchema.integer(
      description:
          'Line number to insert at (1-indexed, alias: insertAt). For edit-file: insert content at this line (do not combine with startLine/endLine). For extract: position in destination file; omit to append to existing file or write from start of new file',
    ),
    'remove_from_source': JsonSchema.boolean(
      description:
          'For extract: whether to remove extracted lines from source file. Default: true (cut). Set false to copy.',
    ),
    'overwrite': JsonSchema.boolean(
      description:
          'For edit-file: confirm replacing the ENTIRE file when no line parameters are given. Default: false — whole-file overwrite without overwrite:true is rejected.',
    ),
  };
  final used = {
    for (final op in operations) ...filesystemAllowedArgsByOperation[op]!,
  };
  properties.removeWhere((key, _) => !used.contains(key));
  return ToolInputSchema(properties: properties, required: ['project_dir']);
}
