import 'dart:io';

import 'package:path/path.dart' as p;

/// A configuration the binary refuses to start with. The message names the
/// offending argument or path, never a value that could be the token.
class ArchitectConfigException implements Exception {
  ArchitectConfigException(this.message);
  final String message;
  @override
  String toString() => 'ArchitectConfigException: $message';
}

/// Parsed configuration for the architect MCP server
/// (external-architect-mcp §3).
///
/// Flag, then environment variable, then default; `--flag=value` only:
///   --project-dir=PATH   (repeatable, required, must exist)
///   --server-url=URL     ARCHITECT_SERVER_URL      https://localhost:9470
///   --token=TOKEN        ARCHITECT_SERVER_TOKEN    none
///   --ca-cert=PATH       ARCHITECT_SERVER_CA_CERT  ~/.architect/public/ca.crt
///                                                  when that file exists
///   --insecure           ARCHITECT_SERVER_INSECURE=true
///   --help, -h
///
/// Unlike the planner package, any other argument is an error (O-D5): a
/// mistyped `--server-url` must not fall back to localhost silently. An
/// empty value (`--token=`, `ARCHITECT_SERVER_TOKEN=`) counts as not given.
class ArchitectConfig {
  ArchitectConfig({
    required this.projectDirs,
    required this.serverUrl,
    required this.token,
    required this.caCertPath,
    required this.insecure,
    this.helpRequested = false,
  });

  static const defaultServerUrl = 'https://localhost:9470';

  /// The registered project directories, absolute and normalized: the
  /// server matches the folder it is sent exactly.
  final List<String> projectDirs;

  /// Base URL without trailing slashes.
  final String serverUrl;

  /// The `mcp` token, or null. Never printed.
  final String? token;

  /// The CA to trust, or null for the system roots.
  final String? caCertPath;

  final bool insecure;
  final bool helpRequested;

  /// True when a server URL and a token are set. The URL has a default, so
  /// this means a token was given. Otherwise every operation but
  /// `list-projects` answers the "not configured" line (O-D6).
  bool get isConfigured => serverUrl.isNotEmpty && token != null;

  /// Parses [args] with [env] (default: [Platform.environment]) for the
  /// fallbacks and for `HOME`, under which the default CA is looked up.
  ///
  /// Throws [ArchitectConfigException] for an unknown argument, a missing
  /// or non-existent `--project-dir`, a CA file that does not exist, or a
  /// server URL that is not http(s). With `--help` nothing is checked.
  static ArchitectConfig parse(List<String> args, {Map<String, String>? env}) {
    final environment = env ?? Platform.environment;
    String? envValue(String name) => _nonEmpty(environment[name]);

    final projectDirs = <String>[];
    String? serverUrl;
    String? token;
    String? caCert;
    var insecure =
        envValue('ARCHITECT_SERVER_INSECURE')?.toLowerCase() == 'true';
    var help = false;
    final unknown = <String>[];

    String? valueOf(String arg, String prefix) =>
        arg.startsWith(prefix) ? arg.substring(prefix.length) : null;

    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '--help' || arg == '-h') {
        help = true;
      } else if (arg == '--insecure') {
        insecure = true;
      } else if (valueOf(arg, '--project-dir=') case final v?) {
        projectDirs.add(v);
      } else if (valueOf(arg, '--server-url=') case final v?) {
        serverUrl = _nonEmpty(v);
      } else if (valueOf(arg, '--token=') case final v?) {
        token = _nonEmpty(v);
      } else if (valueOf(arg, '--ca-cert=') case final v?) {
        caCert = _nonEmpty(v);
      } else {
        unknown.add(_describeArgument(arg, i));
      }
    }

    final url =
        (serverUrl ?? envValue('ARCHITECT_SERVER_URL') ?? defaultServerUrl)
            .replaceAll(RegExp(r'/+$'), '');
    final explicitCa = caCert ?? envValue('ARCHITECT_SERVER_CA_CERT');
    final config = ArchitectConfig(
      projectDirs: [for (final d in projectDirs) p.normalize(p.absolute(d))],
      serverUrl: url,
      token: token ?? envValue('ARCHITECT_SERVER_TOKEN'),
      caCertPath: explicitCa ?? _defaultCaCert(environment),
      insecure: insecure,
      helpRequested: help,
    );
    if (help) return config;

    if (unknown.isNotEmpty) {
      throw ArchitectConfigException(
        'Unknown argument(s): ${unknown.join(', ')}. Only --project-dir=, '
        '--server-url=, --token=, --ca-cert=, --insecure and --help are '
        'accepted, in the --flag=value form.',
      );
    }
    if (config.projectDirs.isEmpty) {
      throw ArchitectConfigException('at least one --project-dir is required');
    }
    for (final dir in config.projectDirs) {
      if (!Directory(dir).existsSync()) {
        throw ArchitectConfigException('Project path does not exist: $dir');
      }
    }
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.isEmpty) {
      throw ArchitectConfigException(
        'the server URL must be an http(s) URL with a host '
        '(--server-url= or ARCHITECT_SERVER_URL)',
      );
    }
    if (explicitCa != null && !File(explicitCa).existsSync()) {
      throw ArchitectConfigException('CA certificate not found: $explicitCa');
    }
    return config;
  }

  @override
  String toString() =>
      'ArchitectConfig(projectDirs: $projectDirs, serverUrl: $serverUrl, '
      'token: ${token == null ? 'not set' : 'set'}, caCertPath: $caCertPath, '
      'insecure: $insecure)';
}

String? _nonEmpty(String? value) =>
    (value == null || value.isEmpty) ? null : value;

/// `~/.architect/public/ca.crt` when it exists: the CA of an
/// architect_server running on this machine with its default data dir.
String? _defaultCaCert(Map<String, String> env) {
  final home = _nonEmpty(env['HOME']) ?? _nonEmpty(env['USERPROFILE']);
  if (home == null) return null;
  final path = p.join(home, '.architect', 'public', 'ca.crt');
  return File(path).existsSync() ? path : null;
}

/// Names an unknown argument without its value: `--tokn=<secret>` is shown
/// as `--tokn`, and a bare value (perhaps a pasted token) only by position.
String _describeArgument(String arg, int index) {
  if (arg.startsWith('-')) return arg.split('=').first;
  return 'argument ${index + 1} (a bare value; use --flag=value)';
}
