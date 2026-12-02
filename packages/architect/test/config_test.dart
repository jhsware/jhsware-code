import 'dart:io';

import 'package:jhsware_code_architect/architect_mcp.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// ArchitectConfig.parse (external-architect-mcp §3, O-D5, O-D6).
void main() {
  late Directory tmp;
  late String project;
  late String home;
  const secret = 'secret-xyz';

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('architect_config_');
    project = p.join(tmp.path, 'proj');
    Directory(project).createSync();
    home = p.join(tmp.path, 'home');
    Directory(home).createSync();
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  /// Parses with an environment holding only [env] and a HOME without a CA.
  ArchitectConfig parse(List<String> args, [Map<String, String>? env]) =>
      ArchitectConfig.parse(args, env: {'HOME': home, ...?env});

  /// Throws a config error whose message matches [message] (a value or a
  /// matcher).
  Matcher configError(Object message) => throwsA(
    isA<ArchitectConfigException>().having(
      (e) => e.message,
      'message',
      message,
    ),
  );

  group('flag, then environment, then default', () {
    test('defaults', () {
      final c = parse(['--project-dir=$project']);
      expect(c.projectDirs, [project]);
      expect(c.serverUrl, 'https://localhost:9470');
      expect(c.token, isNull);
      expect(c.caCertPath, isNull);
      expect(c.insecure, isFalse);
      expect(c.helpRequested, isFalse);
    });

    test('environment over default', () {
      final ca = File(p.join(tmp.path, 'env-ca.crt'))..writeAsStringSync('x');
      final c = parse(
        ['--project-dir=$project'],
        {
          'ARCHITECT_SERVER_URL': 'https://env:1/',
          'ARCHITECT_SERVER_TOKEN': 'env-token',
          'ARCHITECT_SERVER_CA_CERT': ca.path,
        },
      );
      expect(c.serverUrl, 'https://env:1');
      expect(c.token, 'env-token');
      expect(c.caCertPath, ca.path);
    });

    test('flag over environment; trailing slashes stripped', () {
      final ca = File(p.join(tmp.path, 'flag-ca.crt'))..writeAsStringSync('x');
      final c = parse(
        [
          '--project-dir=$project',
          '--server-url=https://flag:2///',
          '--token=flag-token',
          '--ca-cert=${ca.path}',
        ],
        {
          'ARCHITECT_SERVER_URL': 'https://env:1',
          'ARCHITECT_SERVER_TOKEN': 'env-token',
          'ARCHITECT_SERVER_CA_CERT': '/nope/env-ca.crt',
        },
      );
      expect(c.serverUrl, 'https://flag:2');
      expect(c.token, 'flag-token');
      expect(c.caCertPath, ca.path);
    });

    test('an empty value counts as not given', () {
      final c = parse(
        ['--project-dir=$project', '--token=', '--server-url='],
        {'ARCHITECT_SERVER_URL': '', 'ARCHITECT_SERVER_TOKEN': ''},
      );
      expect(c.token, isNull);
      expect(c.serverUrl, ArchitectConfig.defaultServerUrl);
    });

    test('project dirs are repeatable, absolute and normalized', () {
      final other = Directory(p.join(tmp.path, 'other'))..createSync();
      final c = parse([
        '--project-dir=$project/',
        '--project-dir=${other.path}',
      ]);
      expect(c.projectDirs, [project, other.path]);
      final relative = p.relative(project);
      expect(parse(['--project-dir=$relative']).projectDirs, [project]);
    });
  });

  group('--insecure', () {
    test('from the flag', () {
      expect(parse(['--project-dir=$project', '--insecure']).insecure, isTrue);
    });

    test('from the environment, true only', () {
      expect(
        parse(
          ['--project-dir=$project'],
          {'ARCHITECT_SERVER_INSECURE': 'TRUE'},
        ).insecure,
        isTrue,
      );
      expect(
        parse(
          ['--project-dir=$project'],
          {'ARCHITECT_SERVER_INSECURE': '1'},
        ).insecure,
        isFalse,
      );
    });
  });

  group('the CA default', () {
    test('~/.architect/public/ca.crt when it exists', () {
      final ca = File(p.join(home, '.architect', 'public', 'ca.crt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('x');
      expect(parse(['--project-dir=$project']).caCertPath, ca.path);
    });

    test('nothing when it does not exist', () {
      expect(parse(['--project-dir=$project']).caCertPath, isNull);
    });

    test('a given CA that does not exist is an error', () {
      expect(
        () => parse(['--project-dir=$project', '--ca-cert=/nope/ca.crt']),
        configError(contains('CA certificate not found: /nope/ca.crt')),
      );
    });
  });

  group('strictness', () {
    test('an unknown flag is an error naming it', () {
      expect(
        () => parse(['--project-dir=$project', '--server_url=https://x']),
        configError(startsWith('Unknown argument(s): --server_url.')),
      );
    });

    test('the --flag value form is refused (no space-separated values)', () {
      expect(
        () => parse(['--project-dir=$project', '--server-url', 'https://x']),
        configError(contains('--server-url, argument 3')),
      );
    });

    test('a missing --project-dir is an error', () {
      expect(
        () => parse([]),
        configError('at least one --project-dir is required'),
      );
    });

    test('a --project-dir that does not exist is an error', () {
      final missing = p.join(tmp.path, 'missing');
      expect(
        () => parse(['--project-dir=$missing']),
        configError('Project path does not exist: $missing'),
      );
    });

    test('a server URL that is not http(s) is an error', () {
      expect(
        () => parse(['--project-dir=$project', '--server-url=localhost:9470']),
        configError(contains('http(s) URL')),
      );
    });

    test('--help skips every check', () {
      final c = parse(['--help', '--bogus']);
      expect(c.helpRequested, isTrue);
      expect(parse(['-h']).helpRequested, isTrue);
    });
  });

  group('isConfigured', () {
    test('false without a token, true with one', () {
      expect(parse(['--project-dir=$project']).isConfigured, isFalse);
      expect(
        parse(['--project-dir=$project', '--token=t']).isConfigured,
        isTrue,
      );
      expect(
        parse(
          ['--project-dir=$project'],
          {'ARCHITECT_SERVER_TOKEN': 't'},
        ).isConfigured,
        isTrue,
      );
    });
  });

  group('the token is never shown', () {
    test('not in toString', () {
      final c = parse(['--project-dir=$project', '--token=$secret']);
      expect(c.toString(), isNot(contains(secret)));
      expect(c.toString(), contains('token: set'));
    });

    test('not in the error for a mistyped flag or a bare value', () {
      for (final args in [
        ['--project-dir=$project', '--tokn=$secret'],
        ['--project-dir=$project', secret],
        ['--token=$secret'],
        ['--token=$secret', '--project-dir=${p.join(tmp.path, 'missing')}'],
      ]) {
        try {
          parse(args, {'ARCHITECT_SERVER_TOKEN': secret});
          fail('expected a config error for $args');
        } on ArchitectConfigException catch (e) {
          expect(e.message, isNot(contains(secret)));
          expect(e.toString(), isNot(contains(secret)));
        }
      }
    });
  });
}
