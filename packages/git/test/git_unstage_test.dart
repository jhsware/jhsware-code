import 'dart:io';

import 'package:jhsware_code_git/git_mcp.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Tests for the unstage operation.
///
/// Creates real temporary git repositories and verifies that unstage only
/// changes the index (working tree content stays the same), works with and
/// without commits, and enforces allowed paths the same way as add.
void main() {
  group('unstage', () {
    late Directory tempDir;
    late Directory repoDir;

    Future<String> git(List<String> args) async {
      final result = await Process.run(
        'git',
        args,
        workingDirectory: repoDir.path,
        environment: Platform.environment,
      );
      expect(
        result.exitCode,
        0,
        reason: 'git ${args.join(" ")} failed: ${result.stderr}',
      );
      return result.stdout as String;
    }

    /// Porcelain status with every untracked file listed separately.
    Future<String> status() => git(['status', '--porcelain', '-uall']);

    Future<File> writeFile(String relPath, String content) async {
      final file = File(p.join(repoDir.path, relPath));
      await file.parent.create(recursive: true);
      await file.writeAsString(content);
      return file;
    }

    Future<void> initialCommit() async {
      await writeFile('tracked.txt', 'original\n');
      await git(['add', 'tracked.txt']);
      await git(['commit', '--no-gpg-sign', '-m', 'Initial commit']);
    }

    StagingOperations opsFor({
      Directory? projectDir,
      List<String>? allowedPaths,
    }) => StagingOperations(
      workingDir: repoDir,
      projectDir: projectDir ?? repoDir,
      allowedPaths: allowedPaths ?? [repoDir.path],
    );

    Future<String> unstageText(
      List<String>? files, {
      bool all = false,
      StagingOperations? ops,
    }) async {
      final result = await (ops ?? opsFor()).unstage(files, all: all);
      return (result.content.first as TextContent).text;
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('git_unstage_test_');
      repoDir = Directory(p.join(tempDir.path, 'test_repo'));
      await repoDir.create();
      await git(['init']);
      await git(['config', 'user.email', 'test@example.com']);
      await git(['config', 'user.name', 'Test User']);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('unstaging a newly added file makes it untracked again', () async {
      await initialCommit();
      final file = await writeFile('new.txt', 'new content\n');
      await git(['add', 'new.txt']);
      expect(await status(), contains('A  new.txt'));

      final text = await unstageText(['new.txt']);

      expect(text, 'Unstaged files: new.txt');
      expect(await status(), contains('?? new.txt'));
      expect(await file.readAsString(), 'new content\n');
    });

    test('unstaging a modified tracked file keeps the modification', () async {
      await initialCommit();
      final file = await writeFile('tracked.txt', 'modified\n');
      await git(['add', 'tracked.txt']);
      expect(await status(), contains('M  tracked.txt'));

      final text = await unstageText(['tracked.txt']);

      expect(text, 'Unstaged files: tracked.txt');
      expect(await status(), contains(' M tracked.txt'));
      expect(await file.readAsString(), 'modified\n');
    });

    test('works in a repository without commits', () async {
      final file = await writeFile('new.txt', 'new content\n');
      await git(['add', 'new.txt']);
      expect(await status(), contains('A  new.txt'));

      final text = await unstageText(['new.txt']);

      expect(text, 'Unstaged files: new.txt');
      expect(await status(), contains('?? new.txt'));
      expect(await file.readAsString(), 'new content\n');
    });

    test('all=true works in a repository without commits', () async {
      await writeFile('a.txt', 'a\n');
      await writeFile('dir/b.txt', 'b\n');
      await git(['add', '.']);

      final text = await unstageText(null, all: true);

      expect(text, contains('a.txt'));
      expect(text, contains('dir/b.txt'));
      final st = await status();
      expect(st, contains('?? a.txt'));
      expect(st, contains('?? dir/b.txt'));
    });

    test('all=true unstages all staged files', () async {
      await initialCommit();
      await writeFile('a.txt', 'a\n');
      await writeFile('b.txt', 'b\n');
      await git(['add', 'a.txt', 'b.txt']);

      final text = await unstageText(null, all: true);

      expect(text, startsWith('Unstaged files: '));
      expect(text, contains('a.txt'));
      expect(text, contains('b.txt'));
      final st = await status();
      expect(st, contains('?? a.txt'));
      expect(st, contains('?? b.txt'));
      expect(await git(['diff', '--cached', '--name-only']), isEmpty);
    });

    test('files ["."] unstages all staged files', () async {
      await initialCommit();
      await writeFile('a.txt', 'a\n');
      await writeFile('tracked.txt', 'modified\n');
      await git(['add', 'a.txt', 'tracked.txt']);

      final text = await unstageText(['.']);

      expect(text, contains('a.txt'));
      expect(text, contains('tracked.txt'));
      final st = await status();
      expect(st, contains('?? a.txt'));
      expect(st, contains(' M tracked.txt'));
      expect(await git(['diff', '--cached', '--name-only']), isEmpty);
    });

    test('all=true unstages both sides of a staged rename', () async {
      await initialCommit();
      await git(['mv', 'tracked.txt', 'renamed.txt']);

      await unstageText(null, all: true);

      final st = await status();
      expect(st, contains(' D tracked.txt'));
      expect(st, contains('?? renamed.txt'));
      expect(await git(['diff', '--cached', '--name-only']), isEmpty);
      expect(
        await File(p.join(repoDir.path, 'renamed.txt')).readAsString(),
        'original\n',
      );
    });

    test('all=true skips and reports files outside allowed paths', () async {
      await initialCommit();
      await writeFile('lib/a.txt', 'a\n');
      await writeFile('other/b.txt', 'b\n');
      await git(['add', 'lib/a.txt', 'other/b.txt']);

      final text = await unstageText(
        null,
        all: true,
        ops: opsFor(allowedPaths: [p.join(repoDir.path, 'lib')]),
      );

      expect(text, contains('Unstaged files: lib/a.txt'));
      expect(text, contains('Skipped (outside allowed paths):'));
      expect(text, contains('  - other/b.txt'));
      final st = await status();
      expect(st, contains('?? lib/a.txt'));
      expect(st, contains('A  other/b.txt'));
    });

    test('explicit file outside allowed paths is a validation error', () async {
      await initialCommit();
      await writeFile('other/b.txt', 'b\n');
      await git(['add', 'other/b.txt']);
      final libPath = p.join(repoDir.path, 'lib');

      final text = await unstageText([
        'other/b.txt',
      ], ops: opsFor(allowedPaths: [libPath]));

      expect(text, startsWith('Error: '));
      expect(text, contains('None of the specified files are within allowed'));
      expect(text, contains('Denied: other/b.txt'));
      expect(text, contains('Allowed paths:\n  $libPath'));
      expect(await status(), contains('A  other/b.txt'));
    });

    test(
      'explicit files: allowed ones are unstaged, others reported',
      () async {
        await initialCommit();
        await writeFile('lib/a.txt', 'a\n');
        await writeFile('other/b.txt', 'b\n');
        await git(['add', 'lib/a.txt', 'other/b.txt']);

        final text = await unstageText([
          'lib/a.txt',
          'other/b.txt',
        ], ops: opsFor(allowedPaths: [p.join(repoDir.path, 'lib')]));

        expect(text, contains('Unstaged files: lib/a.txt'));
        expect(text, contains('Skipped (outside allowed paths): other/b.txt'));
        final st = await status();
        expect(st, contains('?? lib/a.txt'));
        expect(st, contains('A  other/b.txt'));
      },
    );

    test('returns "Nothing to unstage" when nothing is staged', () async {
      expect(await unstageText(null, all: true), 'Nothing to unstage');

      await initialCommit();
      await writeFile('tracked.txt', 'modified but not staged\n');
      expect(await unstageText(null, all: true), 'Nothing to unstage');
      expect(await unstageText(['.']), 'Nothing to unstage');
    });

    test('requires files or all', () async {
      await initialCommit();

      final noArgs = await unstageText(null);
      expect(noArgs, startsWith('Error: files is required.'));

      final emptyFiles = await unstageText([]);
      expect(emptyFiles, startsWith('Error: files is required.'));
    });

    test('resolves relative paths against a sub-folder projectDir', () async {
      await initialCommit();
      await writeFile('pkg/x.txt', 'x\n');
      await git(['add', 'pkg/x.txt']);
      final pkgDir = Directory(p.join(repoDir.path, 'pkg'));

      final text = await unstageText([
        'x.txt',
      ], ops: opsFor(projectDir: pkgDir, allowedPaths: [pkgDir.path]));

      expect(text, 'Unstaged files: x.txt');
      expect(await status(), contains('?? pkg/x.txt'));
    });
  });
}
