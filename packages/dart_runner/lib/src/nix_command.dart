/// Resolution of the concrete `dart` command for a project, wrapping it in
/// `nix-shell` / `nix develop` when the project declares a nix environment.
library;

import 'dart:convert';
import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';

/// Kind of nix environment detected for a project directory.
enum NixKind { none, shellNix, flakeNix }

/// Cache of nix-kind detection keyed on absolute project directory.
/// Avoids re-checking the filesystem on every MCP invocation.
final Map<String, NixKind> _nixKindCache = {};

/// Detect whether a project uses nix-shell / nix flake.
///
/// Preference order: `shell.nix` > `flake.nix` > none.
/// `shell.nix` wins because a project may ship both (flake for builds,
/// shell.nix for dev env) and we specifically want the dev-env Dart SDK.
NixKind detectNixKind(Directory workingDir) {
  final key = workingDir.path;
  final cached = _nixKindCache[key];
  if (cached != null) return cached;

  NixKind kind;
  if (File('${workingDir.path}/shell.nix').existsSync()) {
    kind = NixKind.shellNix;
  } else if (File('${workingDir.path}/flake.nix').existsSync()) {
    kind = NixKind.flakeNix;
  } else {
    kind = NixKind.none;
  }
  _nixKindCache[key] = kind;
  return kind;
}

/// POSIX single-quote escape: wraps [arg] in single quotes, escaping any
/// embedded single quote as `'\''`. Safe to pass through `sh -c` / `--run`.
String _posixSingleQuoteEscape(String arg) {
  return "'${arg.replaceAll("'", r"'\''")}'";
}

bool? _nixShellAvailableCache;
bool? _nixAvailableCache;

bool _whichExists(String binary) {
  try {
    final result = Process.runSync('which', [binary]);
    return result.exitCode == 0;
  } on ProcessException {
    return false;
  }
}

bool _nixShellAvailable() =>
    _nixShellAvailableCache ??= _whichExists('nix-shell');
bool _nixAvailable() => _nixAvailableCache ??= _whichExists('nix');

/// The resolved command to execute for a given dart invocation.
///
/// If [error] is non-null the caller must return it directly without
/// executing anything.
class ResolvedCommand {
  final String executable;
  final List<String> args;
  final NixKind kind;
  final CallToolResult? error;
  ResolvedCommand(this.executable, this.args, this.kind, {this.error});

  String get display => '$executable ${args.join(' ')}';
}

/// Tracks per-project dirs we've already warned about to avoid log spam when
/// fallback mode is active.
final Set<String> _fallbackWarned = {};

/// Given the project [workingDir] and the requested dart [dartArgs],
/// return the concrete (executable, args) pair to spawn. When the project
/// declares a nix environment, the dart command is wrapped so the
/// project-pinned toolchain is used.
///
/// Behaviour when a required nix binary is missing on PATH:
/// - [allowFallback] = false (default): returns a `ResolvedCommand` whose
///   [error] is a friendly JSON error telling the user to install Nix. The
///   caller should return that error directly without executing anything.
/// - [allowFallback] = true: logs a one-time warning per project and
///   falls back to running the system `dart` directly, unwrapped. Use this
///   when the operator explicitly opted in via `--allow-toolchain-fallback`
///   and accepts that the wrong SDK may be used.
///
/// Strategy (see task memory for rationale / timings):
/// - shell.nix → `nix-shell --run "<escaped dart ...>" shell.nix`
///   (impure — inherits PATH and reuses the cached nix store derivation,
///   so only the first invocation pays the shell-build cost).
/// - flake.nix → `nix develop --command dart <args>` (no escaping needed).
/// - otherwise → `dart <args>` unchanged.
ResolvedCommand getDartCommand(
  Directory projectRoot,
  List<String> dartArgs, {
  required bool allowFallback,
}) {
  final kind = detectNixKind(projectRoot);
  switch (kind) {
    case NixKind.none:
      return ResolvedCommand('dart', dartArgs, kind);
    case NixKind.shellNix:
      if (!_nixShellAvailable()) {
        return _handleMissingNixBinary(
          projectRoot: projectRoot,
          dartArgs: dartArgs,
          kind: kind,
          binary: 'nix-shell',
          declared: 'shell.nix',
          allowFallback: allowFallback,
        );
      }
      final runCmd = [
        'dart',
        ...dartArgs,
      ].map(_posixSingleQuoteEscape).join(' ');
      return ResolvedCommand('nix-shell', [
        '--run',
        runCmd,
        '${projectRoot.path}/shell.nix',
      ], kind);
    case NixKind.flakeNix:
      if (!_nixAvailable()) {
        return _handleMissingNixBinary(
          projectRoot: projectRoot,
          dartArgs: dartArgs,
          kind: kind,
          binary: 'nix',
          declared: 'flake.nix',
          allowFallback: allowFallback,
        );
      }
      return ResolvedCommand('nix', [
        'develop',
        '--command',
        'dart',
        ...dartArgs,
      ], kind);
  }
}

ResolvedCommand _handleMissingNixBinary({
  required Directory projectRoot,
  required List<String> dartArgs,
  required NixKind kind,
  required String binary,
  required String declared,
  required bool allowFallback,
}) {
  if (allowFallback) {
    if (_fallbackWarned.add(projectRoot.path)) {
      logWarning(
        'dart-runner',
        "Project ${projectRoot.path} declares $declared but '$binary' is "
            "not on PATH. --allow-toolchain-fallback is set; falling back "
            "to the system dart. The pinned toolchain is NOT being used.",
      );
    }
    return ResolvedCommand('dart', dartArgs, NixKind.none);
  }
  return ResolvedCommand(
    'dart',
    dartArgs,
    kind,
    error: textResult(
      jsonEncode({
        'status': 'error',
        'error':
            "Project declares $declared but the '$binary' binary was "
            "not found on PATH. Install Nix (https://nixos.org/download), "
            "remove $declared to use the system dart, or restart the server "
            "with --allow-toolchain-fallback to allow a warning-and-fallback "
            "to the system dart.",
      }),
    ),
  );
}
