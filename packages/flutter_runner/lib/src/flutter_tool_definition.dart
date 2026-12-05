import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';

// Definition of the `flutter-runner` MCP tool: operation list, description
// and input schema. The description and the enum are built for the
// operations a server registers, so a server started with --operations
// lists only those. Operations are dispatched in
// bin/flutter_runner_mcp.dart.

/// All operations of the `flutter-runner` tool.
const flutterValidOperations = [
  'analyze',
  'test',
  'run',
  'build',
  'pub-get',
  'pub-overrides',
  'pub-run',
  'gen-l10n',
  'clean',
  'doctor',
  'get_output',
  'list_sessions',
  'cancel',
];

const _flutterOperationLines = {
  'analyze':
      "Run 'fvm flutter analyze' to check for errors (supports target file/directory)",
  'test':
      "Run 'fvm flutter test' to execute tests (reporter: $defaultTestReporter unless 'reporter' says otherwise; failures-only shows why tests failed)",
  'run': "Run 'fvm flutter run' to run the app",
  'build': "Run 'fvm flutter build' to build the app",
  'pub-get': "Run 'fvm flutter pub get' to fetch dependencies",
  'pub-overrides':
      'In a git worktree, re-point relative path deps via a git-ignored pubspec_overrides.yaml',
  'pub-run':
      """Run 'fvm flutter pub run <package> [args...]' - commonly used for code
           generation (e.g. target='build_runner', args=['build', '--delete-conflicting-outputs']).
           The target parameter is REQUIRED and specifies the package to run.""",
  'gen-l10n': """Run 'fvm flutter gen-l10n' to generate localization files from ARB
            files (configured by l10n.yaml). Pass flags such as '--arb-dir' via args.""",
  'clean': "Run 'fvm flutter clean' to clean build artifacts",
  'doctor': "Run 'fvm flutter doctor' to check Flutter installation",
  'get_output': 'Get output chunks from a running or completed session',
  'list_sessions': 'List all active sessions',
  'cancel': 'Cancel a running session',
};

/// Description of the `flutter-runner` tool for the registered [operations].
///
/// [restricted] (the server was started with `--operations`) replaces the
/// worktree notes, which name operations that may not be registered, with
/// a line saying only the listed operations are available.
String flutterToolDescriptionFor(
  List<String> operations, {
  bool restricted = false,
}) {
  final lines = [
    for (final op in operations) '- $op: ${_flutterOperationLines[op]}',
  ].join('\n');
  if (restricted) {
    return '''Run Flutter commands via FVM with support for long-running processes.

Operations:
$lines

For long-running operations, a session_id is returned.
Use get_output with the session_id to poll for output.

Use 'working_dir' (optional) to run commands from a sub-directory of project_dir.
This server was started with --operations: only the operations above are available.''';
  }
  return '''Run Flutter commands via FVM with support for long-running processes.

Operations:
$lines

For long-running operations, a session_id is returned.
Use get_output with the session_id to poll for output.

Use 'working_dir' (optional) to run commands from a sub-directory of project_dir —
useful for monorepo packages (e.g. working_dir='packages/app_core' for code generation).
Git worktrees: working_dir='.worktrees/<slug>' (or '.worktrees/<slug>/<sub-dir>')
runs inside the worktree created by the git tool; project_dir stays the main
checkout. In a fresh worktree, run pub-overrides then pub-get there first: analyze,
test, run, build and pub-run are refused until the worktree has its own package config.''';
}

/// Schema properties only some operations take, and those operations.
const _propertyOperations = {
  'device': {'run'},
  'flavor': {'run', 'build'},
  'reporter': {'test'},
};

/// Input schema of the `flutter-runner` tool for the registered
/// [operations] (`device`, `flavor` and `reporter` only when an operation
/// takes them).
ToolInputSchema flutterToolInputSchemaFor(List<String> operations) {
  final properties = <String, JsonSchema>{
    'project_dir': JsonSchema.string(
      description:
          'Project directory path. Must match one of the registered --project-dir values. REQUIRED for all operations.',
    ),
    'working_dir': JsonSchema.string(
      description:
          'Optional sub-directory within project_dir to run the command from. '
          'Relative path only (no absolute, no "..", no hidden segments, except a leading .worktrees/<slug> to run inside a git worktree). '
          'Example: working_dir="packages/app_core" for monorepo code generation.',
    ),

    'operation': JsonSchema.string(
      description: 'The operation to perform',
      enumValues: operations,
    ),
    'target': JsonSchema.string(
      description:
          'Target file, directory, or build type. Used by analyze, test, run, build, and format. For pub-run this is the package name (REQUIRED), e.g. "build_runner".',
    ),
    'device': JsonSchema.string(
      description: 'Device ID to run on (for run operation)',
    ),
    'flavor': JsonSchema.string(
      description: 'Build flavor (for run/build operations)',
    ),
    'reporter': testReporterSchema(),
    'args': JsonSchema.array(
      items: JsonSchema.string(),
      description: 'Additional arguments to pass to the Flutter command',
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
  };
  properties.removeWhere(
    (key, _) =>
        _propertyOperations[key]?.any(operations.contains) == false,
  );
  return ToolInputSchema(properties: properties, required: ['project_dir']);
}
