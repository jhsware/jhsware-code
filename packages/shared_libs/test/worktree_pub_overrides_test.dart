import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  late Directory tmp;
  late String repo;
  late String worktree;

  void write(String path, String content) => File(path)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  String read(String path) => File(path).readAsStringSync();

  void git(List<String> args, String dir) {
    final result = Process.runSync('git', args, workingDirectory: dir);
    if (result.exitCode != 0) fail('git ${args.join(' ')}: ${result.stderr}');
  }

  YamlMap overridesIn(String dir) =>
      loadYaml(read(p.join(dir, pubspecOverridesFileName))) as YamlMap;

  // Layout: <tmp>/local_pkg is a development package next to the repository;
  // <tmp>/repo/.worktrees/fix-1 is a worktree checkout of the repository.
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('worktree_pub_overrides_');
    repo = p.join(tmp.path, 'repo');
    worktree = p.join(repo, '.worktrees', 'fix-1');
    Directory(p.join(tmp.path, 'local_pkg')).createSync();
    Directory(worktree).createSync(recursive: true);
    git(['init', '-q'], worktree);
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  test('refuses outside a git worktree', () async {
    write(p.join(repo, 'pubspec.yaml'), 'name: app\n');

    final outcome = await writeWorktreePubOverrides(Directory(repo));

    expect(outcome.error, contains('only runs inside a git worktree'));
  });

  test('refuses without a pubspec.yaml', () async {
    final outcome = await writeWorktreePubOverrides(Directory(worktree));

    expect(outcome.error, contains('No pubspec.yaml'));
  });

  test(
    're-points escaping path dependencies and leaves in-repo ones',
    () async {
      write(p.join(worktree, 'pubspec.yaml'), '''
name: app
dependencies:
  http: ^1.0.0
  local_pkg:
    path: ../local_pkg
  inner:
    path: packages/inner
dev_dependencies:
  dev_pkg:
    path: ../dev_pkg
''');

      final outcome = await writeWorktreePubOverrides(Directory(worktree));

      expect(outcome.error, isNull);
      expect(outcome.file, equals(p.join(worktree, pubspecOverridesFileName)));
      expect(outcome.rewritten, {
        'local_pkg': '../../../local_pkg',
        'dev_pkg': '../../../dev_pkg',
      });
      expect(read(outcome.file!), startsWith(pubOverridesMarker));
      final overrides =
          overridesIn(worktree)['dependency_overrides'] as YamlMap;
      expect(overrides.keys, unorderedEquals(['local_pkg', 'dev_pkg']));
      expect(overrides['local_pkg']['path'], '../../../local_pkg');
      // The re-pointed path reaches the package from the worktree.
      expect(
        Directory(p.join(worktree, '../../../local_pkg')).existsSync(),
        isTrue,
      );
    },
  );

  test(
    'adds the file to .gitignore once and overwrites its own file',
    () async {
      write(p.join(worktree, '.gitignore'), 'build/');
      write(p.join(worktree, 'pubspec.yaml'), '''
name: app
dependencies:
  local_pkg:
    path: ../local_pkg
''');

      final first = await writeWorktreePubOverrides(Directory(worktree));
      final second = await writeWorktreePubOverrides(Directory(worktree));

      expect(first.gitignoreUpdated, isTrue);
      expect(second.error, isNull);
      expect(second.gitignoreUpdated, isFalse);
      expect(
        read(p.join(worktree, '.gitignore')),
        equals('build/\n$pubspecOverridesFileName\n'),
      );
    },
  );

  test('sub-folder project is mapped to the same folder in the main '
      'checkout', () async {
    final app = p.join(worktree, 'apps', 'app');
    write(p.join(app, 'pubspec.yaml'), '''
name: app
dependencies:
  local_pkg:
    path: ../../../local_pkg
  shared:
    path: ../../shared
''');

    final outcome = await writeWorktreePubOverrides(Directory(app));

    expect(outcome.rewritten, {'local_pkg': '../../../../../local_pkg'});
    expect(
      read(p.join(worktree, '.gitignore')),
      contains(pubspecOverridesFileName),
    );
  });

  test('writes nothing when no path dependency leaves the worktree', () async {
    write(p.join(worktree, 'pubspec.yaml'), '''
name: app
dependencies:
  inner:
    path: packages/inner
dependency_overrides:
  http: 1.2.0
''');

    final outcome = await writeWorktreePubOverrides(Directory(worktree));

    expect(outcome.error, isNull);
    expect(outcome.file, isNull);
    expect(
      File(p.join(worktree, pubspecOverridesFileName)).existsSync(),
      isFalse,
    );
    expect(File(p.join(worktree, '.gitignore')).existsSync(), isFalse);
  });

  test("carries over the pubspec's dependency_overrides", () async {
    write(p.join(worktree, 'pubspec.yaml'), '''
name: app
dependencies:
  http: ^1.0.0
dependency_overrides:
  http: 1.2.0
  local_pkg:
    path: ../local_pkg
''');

    await writeWorktreePubOverrides(Directory(worktree));

    final overrides = overridesIn(worktree)['dependency_overrides'] as YamlMap;
    expect(overrides['http'], '1.2.0');
    expect(overrides['local_pkg']['path'], '../../../local_pkg');
  });

  test("main checkout's untracked override file replaces the pubspec's "
      'overrides', () async {
    write(p.join(worktree, 'pubspec.yaml'), '''
name: app
dependencies:
  local_pkg:
    path: ../local_pkg
dependency_overrides:
  http: 1.2.0
''');
    write(p.join(repo, pubspecOverridesFileName), '''
dependency_overrides:
  other:
    path: ../other_pkg
  inner:
    path: packages/inner
resolution: null
''');

    final outcome = await writeWorktreePubOverrides(Directory(worktree));

    expect(outcome.rewritten, {
      'other': '../../../other_pkg',
      'local_pkg': '../../../local_pkg',
    });
    final doc = overridesIn(worktree);
    final overrides = doc['dependency_overrides'] as YamlMap;
    expect(overrides.keys, unorderedEquals(['other', 'inner', 'local_pkg']));
    expect(overrides['inner']['path'], 'packages/inner');
    expect(doc.containsKey('resolution'), isTrue);
  });

  test('warns and refuses when the override file is tracked by git', () async {
    write(p.join(worktree, 'pubspec.yaml'), '''
name: app
dependencies:
  local_pkg:
    path: ../local_pkg
''');
    final tracked = p.join(worktree, pubspecOverridesFileName);
    write(tracked, 'dependency_overrides:\n');
    git(['add', pubspecOverridesFileName], worktree);

    final outcome = await writeWorktreePubOverrides(Directory(worktree));

    expect(outcome.error, contains('WARNING'));
    expect(outcome.error, contains('tracked by git'));
    expect(read(tracked), 'dependency_overrides:\n');
  });

  test('refuses to overwrite an override file it did not generate', () async {
    write(p.join(worktree, 'pubspec.yaml'), '''
name: app
dependencies:
  local_pkg:
    path: ../local_pkg
''');
    final own = p.join(worktree, pubspecOverridesFileName);
    write(own, 'dependency_overrides:\n');

    final outcome = await writeWorktreePubOverrides(Directory(worktree));

    expect(outcome.error, contains('not generated by pub-overrides'));
    expect(read(own), 'dependency_overrides:\n');
  });
}
