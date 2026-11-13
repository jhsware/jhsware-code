import 'dart:convert';
import 'dart:io';

import 'package:jhsware_code_filesystem/src/read_operations.dart';
import 'package:jhsware_code_filesystem/src/write_operations.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

String resultText(CallToolResult result) {
  final content = result.content.first;
  if (content is TextContent) return content.text;
  throw StateError('Expected TextContent, got ${content.runtimeType}');
}

Future<void> _git(String dir, List<String> args) async {
  final result = await Process.run('git', [
    '-c',
    'user.name=Test',
    '-c',
    'user.email=test@example.com',
    '-c',
    'commit.gpgsign=false',
    ...args,
  ], workingDirectory: dir);
  if (result.exitCode != 0) {
    throw StateError('git ${args.join(' ')} failed: ${result.stderr}');
  }
}

Future<void> _write(String path, String content) async {
  await File(path).parent.create(recursive: true);
  await File(path).writeAsString(content);
}

void main() {
  late Directory tempDir;
  late String repo;
  late String worktree;

  String main_(String rel) => p.join(repo, rel);
  String wt(String rel) => p.join(worktree, rel);

  FileReadOperations readOps({String? projectDir, List<String>? allowed}) =>
      FileReadOperations(
        workingDir: Directory(projectDir ?? repo),
        allowedPaths: allowed ?? [main_('lib'), main_('pkg')],
      );

  FileWriteOperations writeOps({String? projectDir, List<String>? allowed}) =>
      FileWriteOperations(
        workingDir: Directory(projectDir ?? repo),
        allowedPaths: allowed ?? [main_('lib'), main_('pkg')],
      );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('worktree_access_test_');
    repo = p.join(tempDir.path, 'repo');
    await _write(main_('lib/a.dart'), 'main a\nline2\nline3\n');
    await _write(main_('lib/b.dart'), 'main b\n');
    await _write(main_('lib/.hidden.txt'), 'needle\n');
    await _write(main_('secret/a.dart'), 'secret\n');
    await _write(main_('pkg/lib/a.dart'), 'pkg a\n');
    await _git(repo, ['init', '-q']);
    await _git(repo, ['add', '.']);
    await _git(repo, ['commit', '-q', '-m', 'init']);
    worktree = p.join(repo, '.worktrees', 'feat-x');
    await _git(repo, ['worktree', 'add', '-q', worktree, '-b', 'feat-x']);
    await _write(wt('lib/a.dart'), 'worktree a\nline2\nline3\n');
  });

  tearDown(() async {
    await tempDir.delete(recursive: true);
  });

  group('reads', () {
    test('read-file returns the worktree copy', () async {
      final text = resultText(
        await readOps().readFile('.worktrees/feat-x/lib/a.dart'),
      );
      expect(text, contains('worktree a'));
      expect(
        resultText(await readOps().readFile('lib/a.dart')),
        contains('main a'),
      );
    });

    test('read-files reads worktree and main paths', () async {
      final text = resultText(
        await readOps().readFiles([
          '.worktrees/feat-x/lib/a.dart',
          'lib/a.dart',
        ]),
      );
      expect(text, contains('.worktrees/feat-x/lib/a.dart:'));
      expect(text, contains('worktree a'));
      expect(text, contains('main a'));
    });

    test('list-content uses the worktree prefix and hides dot files', () async {
      final text = resultText(
        await readOps().listContent('.worktrees/feat-x/lib'),
      );
      final lines = text.split('\n');
      expect(lines, isNotEmpty);
      for (final line in lines) {
        expect(line, startsWith('.worktrees/feat-x/lib/'));
      }
      expect(text, contains('.worktrees/feat-x/lib/a.dart'));
      expect(text, isNot(contains('.hidden')));
    });

    test('search-text uses the worktree prefix and hides dot files', () async {
      final matches =
          jsonDecode(
                resultText(
                  await readOps().searchText(
                    '.worktrees/feat-x/lib',
                    'worktree a|needle',
                    null,
                    true,
                  ),
                ),
              )
              as List;
      expect(matches, hasLength(1));
      expect(matches.single['file'], '.worktrees/feat-x/lib/a.dart');
    });

    test('a bare .worktrees points to worktree-list', () async {
      final text = resultText(await readOps().listContent('.worktrees'));
      expect(text, contains('worktree-list'));
    });

    test('listing and searching . exclude .worktrees', () async {
      final ops = readOps(allowed: [repo]);
      final listing = resultText(await ops.listContent('.'));
      expect(listing, contains('lib/a.dart'));
      expect(listing, isNot(contains('.worktrees')));

      final search = resultText(
        await ops.searchText('.', 'worktree a', null, true),
      );
      expect(search, '[]');
      final mainSearch = resultText(
        await ops.searchText('.', 'main a', null, true),
      );
      expect(mainSearch, contains('lib/a.dart'));
      expect(mainSearch, isNot(contains('.worktrees')));
    });
  });

  group('writes', () {
    test('create-file writes only the worktree copy', () async {
      final text = resultText(
        await writeOps().createFile('.worktrees/feat-x/lib/new.dart', 'x'),
      );
      expect(text, contains('Created file'));
      expect(File(wt('lib/new.dart')).existsSync(), isTrue);
      expect(File(main_('lib/new.dart')).existsSync(), isFalse);
    });

    test('edit-file changes only the worktree copy', () async {
      await writeOps().editFile(
        '.worktrees/feat-x/lib/b.dart',
        'edited b',
        1,
        1,
      );
      expect(File(wt('lib/b.dart')).readAsStringSync(), contains('edited b'));
      expect(File(main_('lib/b.dart')).readAsStringSync(), 'main b\n');
    });

    test('extract moves lines inside the worktree only', () async {
      final text = resultText(
        await writeOps().extractLines(
          '.worktrees/feat-x/lib/a.dart',
          '.worktrees/feat-x/lib/c.dart',
          2,
          3,
          null,
          true,
        ),
      );
      expect(text, contains('Extracted lines 2-3'));
      expect(File(wt('lib/c.dart')).readAsStringSync(), 'line2\nline3\n');
      expect(File(wt('lib/a.dart')).readAsStringSync(), 'worktree a\n');
      expect(File(main_('lib/c.dart')).existsSync(), isFalse);
      expect(
        File(main_('lib/a.dart')).readAsStringSync(),
        'main a\nline2\nline3\n',
      );
    });

    test('create-directory works below a worktree root only', () async {
      final ops = writeOps();
      final ok = resultText(
        await ops.createDirectory('.worktrees/feat-x/lib/new'),
      );
      expect(ok, contains('Created directory'));
      expect(Directory(wt('lib/new')).existsSync(), isTrue);

      for (final path in [
        '.worktrees',
        '.worktrees/feat-x',
        '.worktrees/new-slug',
      ]) {
        final text = resultText(await ops.createDirectory(path));
        expect(text, contains('worktree-create'), reason: path);
      }
      expect(Directory(main_('.worktrees/new-slug')).existsSync(), isFalse);
    });

    test('a missing worktree is never created implicitly', () async {
      final text = resultText(
        await writeOps().createFile('.worktrees/missing/lib/a.dart', 'x'),
      );
      expect(text, contains('does not exist'));
      expect(text, contains('worktree-create'));
      expect(Directory(main_('.worktrees/missing')).existsSync(), isFalse);
    });
  });

  group('restrictions', () {
    test('worktree paths use the main checkout allowed paths', () async {
      final read = readOps(allowed: [main_('lib')]);
      expect(
        resultText(await read.readFile('.worktrees/feat-x/lib/a.dart')),
        contains('worktree a'),
      );
      expect(
        resultText(await read.readFile('.worktrees/feat-x/secret/a.dart')),
        contains('Not allowed for: .worktrees/feat-x/secret/a.dart'),
      );
      final write = writeOps(allowed: [main_('lib')]);
      expect(
        resultText(
          await write.createFile('.worktrees/feat-x/secret/b.dart', 'x'),
        ),
        contains('Not allowed'),
      );
      expect(File(wt('secret/b.dart')).existsSync(), isFalse);
    });

    test('hidden segments and .. inside the worktree are refused', () async {
      expect(
        resultText(await readOps().readFile('.worktrees/feat-x/.git')),
        contains('No hidden'),
      );
      final text = resultText(
        await writeOps().createFile('.worktrees/feat-x/lib/../x.dart', 'x'),
      );
      expect(text, contains('Error'));
      expect(File(wt('x.dart')).existsSync(), isFalse);
    });

    test('slug dirs that are not git worktrees are refused', () async {
      await _write(main_('.worktrees/fake/lib/a.dart'), 'fake\n');
      await Directory(main_('.worktrees/fake/.git')).create();
      expect(
        resultText(await readOps().readFile('.worktrees/fake/lib/a.dart')),
        contains('not a git worktree'),
      );

      final outside = p.join(tempDir.path, 'outside');
      await _write(p.join(outside, 'lib', 'a.dart'), 'outside\n');
      await _write(p.join(outside, '.git'), 'gitdir: /nowhere\n');
      await Link(main_('.worktrees/link')).create(outside);
      expect(
        resultText(await readOps().readFile('.worktrees/link/lib/a.dart')),
        contains('outside'),
      );
      expect(
        resultText(
          await writeOps().createFile('.worktrees/link/lib/b.dart', 'x'),
        ),
        contains('resolves outside'),
      );
      expect(File(p.join(outside, 'lib', 'b.dart')).existsSync(), isFalse);
    });
  });

  group('project layouts', () {
    test(
      'a sub-folder project maps into the same folder of the worktree',
      () async {
        final pkg = main_('pkg');
        final allowed = [p.join(pkg, 'lib')];
        final read = readOps(projectDir: pkg, allowed: allowed);
        expect(
          resultText(await read.readFile('.worktrees/feat-x/lib/a.dart')),
          contains('pkg a'),
        );
        final write = writeOps(projectDir: pkg, allowed: allowed);
        await write.createFile('.worktrees/feat-x/lib/z.dart', 'z');
        expect(File(wt('pkg/lib/z.dart')).existsSync(), isTrue);
        expect(File(p.join(pkg, 'lib', 'z.dart')).existsSync(), isFalse);
      },
    );

    test('a session registered on a worktree uses normal paths', () async {
      final read = readOps(
        projectDir: worktree,
        allowed: [p.join(worktree, 'lib')],
      );
      expect(
        resultText(await read.readFile('.worktrees/feat-x/lib/a.dart')),
        contains('not available'),
      );
      expect(
        resultText(await read.readFile('lib/a.dart')),
        contains('worktree a'),
      );
    });
  });
}
