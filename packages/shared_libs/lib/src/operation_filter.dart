import 'package:mcp_dart/mcp_dart.dart';

import 'result_helpers.dart';

/// The runners' session operations. With `--operations=<list>` dart-runner
/// and flutter-runner always register them beside the listed operations,
/// because `analyze` and `test` answer with a `session_id` whose output is
/// read with `get_output`.
const runnerSessionOperations = ['get_output', 'list_sessions', 'cancel'];

/// Work out which operations an MCP tool registers, from its start-up flags.
///
/// - Neither flag: every operation in [all].
/// - [readOnly] (`--read-only`): only the operations of [all] that are in
///   [readOnlySubset].
/// - [only] (`--operations=a,b,c`): only the operations of [all] that are in
///   [only] or in [alwaysRegistered] (for the runners: the session operations
///   needed to read a result).
///
/// When both are given, an operation must pass both. The result keeps the
/// order of [all]. Throws an [ArgumentError] naming every entry of [only]
/// that is not in [all], so a typo never silently drops an operation.
List<String> registeredOperations({
  required List<String> all,
  List<String> readOnlySubset = const [],
  bool readOnly = false,
  List<String>? only,
  List<String> alwaysRegistered = const [],
}) {
  if (only != null) {
    final unknown = only.where((name) => !all.contains(name)).toList();
    if (unknown.isNotEmpty) {
      throw ArgumentError(
        'Unknown operation${unknown.length == 1 ? '' : 's'}: '
        '${unknown.join(', ')}. Valid operations: ${all.join(', ')}',
      );
    }
  }
  return all.where((name) {
    if (readOnly && !readOnlySubset.contains(name)) return false;
    if (only != null &&
        !only.contains(name) &&
        !alwaysRegistered.contains(name)) {
      return false;
    }
    return true;
  }).toList();
}

/// Validation error when [operation] is not one of the [registered]
/// operations of a server started with [startedWith] (`--read-only`,
/// `--operations`), or null when it is (or no operation was given).
///
/// Defence in depth: such a server does not list the operation, and the
/// MCP layer refuses one outside the schema enum; this refuses it should a
/// client send one anyway. Call it only when the flag was given.
CallToolResult? operationNotRegisteredError(
  String? operation,
  List<String> registered, {
  required String startedWith,
}) {
  if (operation == null || registered.contains(operation)) return null;
  return validationError(
    'operation',
    'Operation "$operation" is not available: this server was started '
        'with $startedWith. Available: ${registered.join(', ')}',
  );
}