import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';

// Definition of the `dart-runner` MCP tool: operation list, description and
// input schema. The description and the enum are built for the operations
// a server registers, so a server started with --operations lists only
// those. Operations are dispatched in bin/dart_runner_mcp.dart.

/// All operations of the `dart-runner` tool.
const dartValidOperations = [
  'analyze',
  'test',
  'run',
  'format',
  'pub-get',
  'pub-overrides',
  'pub-run',
  'get_output',
  'list_sessions',
  'cancel',
];

const _dartOperationLines = {
  'analyze':
      "Run 'dart analyze' to check for errors (supports target file/directory)",
  'test':
      "Run 'dart test' to execute tests (reporter: $defaultTestReporter unless 'reporter' says otherwise; failures-only shows why tests failed)",
  'run': "Run 'dart run' to execute a Dart program",
  'format':
      "Run 'dart format' on the given target file or directory (target is REQUIRED)",
  'pub-get': "Run 'dart pub get' to fetch dependencies",
  'pub-overrides':
      'In a git worktree, re-point relative path deps via a git-ignored pubspec_overrides.yaml',
  'pub-run': """Run 'dart pub run <package> [args...]' - used for code generation
           (e.g. target='build_runner', args=['build', '--delete-conflicting-outputs']).
           The target parameter is REQUIRED and specifies the package to run.
           Note: For modern Dart projects, prefer the 'run' operation with
           target='<package>:<executable>' (e.g. 'build_runner:build_runner').""",
  'get_output': 'Get output chunks from a running or completed session',
  'list_sessions': 'List all active sessions',
  'cancel': 'Cancel a running session',
};

/// Description of the `dart-runner` tool for the registered [operations].
///
/// [restricted] (the server was started with `--operations`) replaces the
/// worktree notes, which name operations that may not be registered, with
/// a line saying only the listed operations are available.
String dartToolDescriptionFor(
  List<String> operations, {
  bool restricted = false,
}) {
  final lines = [
    for (final op in operations) '- $op: ${_dartOperationLines[op]}',
  ].join('\n');
  if (restricted) {
    return '''Run Dart commands with support for long-running processes.

Operations:
$lines

For long-running operations, a session_id is returned.
Use get_output with the session_id to poll for output.

Use 'working_dir' (optional) to run commands from a sub-directory of project_dir.
This server was started with --operations: only the operations above are available.''';
  }
  return '''Run Dart commands with support for long-running processes.

Operations:
$lines

For long-running operations (analyze, test, run), a session_id is returned.
Use get_output with the session_id to poll for output.

Use 'working_dir' (optional) to run commands from a sub-directory of project_dir —
useful for monorepo packages (e.g. working_dir='packages/foo' for code generation).
Git worktrees: working_dir='.worktrees/<slug>' (or '.worktrees/<slug>/<sub-dir>')
runs inside the worktree created by the git tool; project_dir stays the main
checkout. In a fresh worktree, run pub-overrides then pub-get there first: analyze,
test, run and pub-run are refused until the worktree has its own package config.''';
}

/// Input schema of the `dart-runner` tool for the registered [operations].
ToolInputSchema dartToolInputSchemaFor(List<String> operations) =>
    ToolInputSchema(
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
          enumValues: operations,
        ),
        'target': JsonSchema.string(
          description:
              'Target file or directory for run/test/analyze operations (default: current directory). '
              'REQUIRED for format: the file or directory to format (no default, never the whole project implicitly). '
              'For pub-run this is the package name (REQUIRED), e.g. "build_runner".',
        ),
        'reporter': testReporterSchema(),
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
    );
