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
