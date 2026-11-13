/// Per-project detection of whether Flutter commands run through FVM.
library;

import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';

/// Per-project FVM resolution.
class FvmResolver {
  /// When true, projects that declare `.fvm/` but have no `fvm` binary on
  /// PATH are transparently downgraded to "use system flutter" with a
  /// single warning per project (the pinned SDK is NOT used). When false
  /// (default), the resolver reports `fvmBinaryMissing: true` and callers
  /// should fail fast.
  final bool allowFallback;

  final Map<String, FvmResolution> _cache = {};
  final Set<String> _fallbackWarned = {};
  bool? _fvmBinaryAvailable;

  FvmResolver({this.allowFallback = false});

  Future<FvmResolution> resolve(String projectDir) async {
    final cached = _cache[projectDir];
    if (cached != null) return cached;

    final fvmDir = Directory('$projectDir/.fvm');
    final hasFvmDir = await fvmDir.exists();

    if (!hasFvmDir) {
      final res = const FvmResolution(useFvm: false, fvmBinaryMissing: false);
      _cache[projectDir] = res;
      return res;
    }

    // .fvm exists - we need fvm on PATH to honor the pinned version.
    final fvmAvailable = await _checkFvmBinary();
    if (fvmAvailable) {
      final res = const FvmResolution(useFvm: true, fvmBinaryMissing: false);
      _cache[projectDir] = res;
      return res;
    }

    if (allowFallback) {
      if (_fallbackWarned.add(projectDir)) {
        logWarning(
          'flutter-runner',
          "Project $projectDir has .fvm but the 'fvm' binary is not on "
              "PATH. --allow-toolchain-fallback is set; falling back to "
              "the system flutter. The pinned SDK is NOT being used.",
        );
      }
      final res = const FvmResolution(useFvm: false, fvmBinaryMissing: false);
      _cache[projectDir] = res;
      return res;
    }

    final res = const FvmResolution(useFvm: false, fvmBinaryMissing: true);
    _cache[projectDir] = res;
    return res;
  }

  Future<bool> _checkFvmBinary() async {
    final cached = _fvmBinaryAvailable;
    if (cached != null) return cached;
    try {
      final result = await Process.run('which', ['fvm']);
      final available = result.exitCode == 0;
      _fvmBinaryAvailable = available;
      return available;
    } catch (_) {
      _fvmBinaryAvailable = false;
      return false;
    }
  }
}

/// Resolution for a single project_dir's FVM status.

class FvmResolution {
  /// True when the project has .fvm AND fvm is on PATH; commands should be
  /// prefixed with `fvm`.
  final bool useFvm;

  /// True when the project has .fvm but the `fvm` binary is missing on the
  /// host. Caller should surface a friendly install hint and not silently
  /// fall back to the system flutter (which would use the wrong SDK).
  final bool fvmBinaryMissing;

  const FvmResolution({required this.useFvm, required this.fvmBinaryMissing});
}

/// The executable and arguments for a Flutter invocation: `fvm flutter ...`
/// when the project uses FVM, plain `flutter ...` otherwise.
(String, List<String>) flutterCommand(bool useFvm, List<String> flutterArgs) {
  if (useFvm) {
    return ('fvm', ['flutter', ...flutterArgs]);
  } else {
    return ('flutter', flutterArgs);
  }
}
