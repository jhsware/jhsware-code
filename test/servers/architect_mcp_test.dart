import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'test_helpers.dart';

const _script = 'packages/architect/bin/architect_mcp.dart';
const _secret = 'secret-xyz';

/// The binary's environment: the developer's own ARCHITECT_* values must not
/// leak into the test (an empty value counts as not set).
Map<String, String> _env([Map<String, String> more = const {}]) => {
  'ARCHITECT_SERVER_URL': '',
  'ARCHITECT_SERVER_TOKEN': '',
  'ARCHITECT_SERVER_CA_CERT': '',
  'ARCHITECT_SERVER_INSECURE': '',
  ...more,
};

/// Starts the server and waits until it says it is running on stdio.
Future<(Process, StringBuffer)> _start(
  List<String> args,
  Map<String, String> env,
) async {
  final dill = await compileToKernel(_script);
  final process = await Process.start('dart', [
    'run',
    dill,
    ...args,
  ], environment: env);
  final stderrBuffer = StringBuffer();
  final ready = Completer<void>();
  process.stderr.transform(utf8.decoder).listen((data) {
    stderrBuffer.write(data);
    if (stderrBuffer.toString().contains('running on stdio') &&
        !ready.isCompleted) {
      ready.complete();
    }
  });
  process.stdout.drain<void>();
  await ready.future.timeout(const Duration(seconds: 10), onTimeout: () {});
  return (process, stderrBuffer);
}

Future<ProcessResult> _run(List<String> args, Map<String, String> env) async {
  final dill = await compileToKernel(_script);
  return Process.run('dart', ['run', dill, ...args], environment: env);
}

/// Startup of `jhsware-code-architect` (external-architect-mcp §3, §8).
void main() {
  setUpAll(() async {
    await compileToKernel(_script);
  });

  test('starts with only --project-dir, not configured', () async {
    final (process, stderrBuffer) = await _start(['--project-dir=.'], _env());
    await stopServer(process);
    final err = stderrBuffer.toString();
    expect(err, contains('Architect MCP Server running on stdio'));
    expect(err, contains('not configured'));
  });

  test('exits with usage on an unknown flag', () async {
    final result = await _run(['--project-dir=.', '--bogus=1'], _env());
    expect(result.exitCode, 1);
    expect(result.stderr, contains('Unknown argument(s): --bogus.'));
    expect(result.stderr, contains('Usage: jhsware-code-architect'));
  });

  test('--help prints usage and exits 0', () async {
    final result = await _run(['--help'], _env());
    expect(result.exitCode, 0);
    expect(result.stderr, contains('Usage: jhsware-code-architect'));
    expect(result.stderr, contains('architect_server token issue'));
  });

  group('the token never appears in stderr', () {
    test('when it starts', () async {
      final (process, stderrBuffer) = await _start([
        '--project-dir=.',
        '--server-url=http://127.0.0.1:9',
      ], _env({'ARCHITECT_SERVER_TOKEN': _secret}));
      await stopServer(process);
      final err = stderrBuffer.toString();
      expect(err, contains('token set'));
      expect(err, isNot(contains(_secret)));
    });

    test('on every start-up error', () async {
      for (final args in [
        ['--project-dir=.', '--tokn=$_secret'],
        ['--project-dir=.', _secret],
        ['--token=$_secret'],
        ['--token=$_secret', '--project-dir=/no/such/dir'],
        ['--token=$_secret', '--project-dir=.', '--ca-cert=/no/ca.crt'],
        ['--token=$_secret', '--project-dir=.', '--server-url=$_secret'],
      ]) {
        final result = await _run(
          args,
          _env({'ARCHITECT_SERVER_TOKEN': _secret}),
        );
        expect(result.exitCode, 1, reason: '$args');
        expect(result.stderr, isNot(contains(_secret)), reason: '$args');
      }
    });
  });
}
