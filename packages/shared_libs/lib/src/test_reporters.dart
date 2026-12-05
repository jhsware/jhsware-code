/// The test reporter rule shared by the dart-runner and flutter-runner
/// `test` operations: which reporters a call may ask for, the default, and
/// the `reporter` property of their input schema.
library;

import 'package:mcp_dart/mcp_dart.dart';

/// Reporters the `test` operation accepts, the default first. `compact`
/// (meant for a terminal) and `github` (meant for GitHub Actions) are left
/// out: the output is read by an agent.
const testReporters = ['silent', 'failures-only', 'expanded', 'json'];

/// Reporter of the `test` operation when the call names none.
const defaultTestReporter = 'silent';

/// The `reporter` property of a runner's input schema.
JsonSchema testReporterSchema() => JsonSchema.string(
  description:
      'Test reporter for the test operation (default: $defaultTestReporter). '
      'silent: no test results, only the exit code and any output the tests print. '
      'failures-only: each failing test with its error and stack trace, then a summary line; '
      'passing tests print nothing. Use it to see why tests failed. '
      'expanded: a line for every test, then the failures. '
      'json: machine-readable events, one per line.',
  enumValues: testReporters,
);
