import 'dart:io';

import 'package:jhsware_code_git/git_mcp.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Tests for the two-phase `worktree-merge` operation.
///
/// Each test uses a real temporary repository with an initial commit on
/// `master` and a worktree for `feat-x` at `<repo>/.worktrees/feat-x`.
void main() {
  late Directory tempDir;
  late String repo;
  late String wt;

  Future<ProcessResult> rawGit(List<String> args, {String? cwd}) =>
      Process.run('git', args, workingDirectory: cwd ?? repo);

  Future<String> git(List<String> args, {String? cwd}) async {
    final result = await rawGit(args, cwd: cwd);
    expect(result.exitCode, 0, reason: 'git $args: ${result.stderr}');
    return (result.stdout as String).trim();
  }

  Future<void> writeFile(String root, String rel, String content) async {
    final file = File(p.join(root, rel));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<String> readFile(String root, String rel) =>
      File(p.join(root, rel)).readAsString();

  Future<void> commitFile(
    String root,
    String rel,
    String content,
    String message,
  ) async {
    await writeFile(root, rel, content);
    await git(['add', rel], cwd: root);
    await git(['commit', '--no-gpg-sign', '-m', message], cwd: root);
  }

  /// HEAD, branch, status, index and a.txt of the main checkout.
  Future<List<String>> mainState() async => [
    await git(['rev-parse', 'HEAD']),
    await git(['rev-parse', '--abbrev-ref', 'HEAD']),
    await git(['status', '--porcelain', '-uall']),
    await git(['diff', '--cached']),
    await readFile(repo, 'a.txt'),
  ];

  Future<int> parentCount(String rev, {String? cwd}) async {
    final line = await git(['rev-list', '--parents', '-n1', rev], cwd: cwd);
    return line.split(' ').length - 1;
  }

  Future<bool> hasMergeHead(String cwd) async =>
      (await rawGit([
        'rev-parse',
        '-q',
        '--verify',
        'MERGE_HEAD',
      ], cwd: cwd)).exitCode ==
      0;

  Future<String> merge({
    String? branch = 'feat-x',
    String? into,
    bool abort = false,
    String? gitRoot,
  }) async {
    final result = await worktreeMerge(
      gitRoot: Directory(gitRoot ?? repo),
      branch: branch,
      into: into,
      abort: abort,
    );
    return (result.content.first as TextContent).text;
  }

  /// Base and branch both change a.txt, so Phase A conflicts.
  Future<void> createConflict() async {
    await commitFile(repo, 'a.txt', 'main\n', 'Change a on master');
    await commitFile(wt, 'a.txt', 'branch\n', 'Change a on feat-x');
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('git_wt_merge_');
    repo = p.join(tempDir.path, 'repo');
    wt = p.join(repo, '.worktrees', 'feat-x');
    await Directory(repo).create();
    await git(['init', '--initial-branch=master']);
    await git(['config', 'user.email', 'test@example.com']);
    await git(['config', 'user.name', 'Test User']);
    await git(['config', 'commit.gpgsign', 'false']);
    await commitFile(repo, 'a.txt', 'a\n', 'Initial commit');
    await File(
      p.join(repo, '.git', 'info', 'exclude'),
    ).writeAsString('/.worktrees/\n', mode: FileMode.append);
    await git(['worktree', 'add', '-b', 'feat-x', wt]);
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('definition', () {
    test('registers worktree-merge with branch, into and abort', () {
      expect(gitValidOperations, contains('worktree-merge'));
      expect(gitAllowedArgsByOperation['worktree-merge'], {
        'project_dir',
        'operation',
        'branch',
        'into',
        'abort',
      });
      expect(gitToolDescription, contains('- worktree-merge: '));
      final properties =
          gitToolInputSchema.toJson()['properties'] as Map<String, dynamic>;
      expect(properties.keys, containsAll(['into', 'abort']));
    });

    test('rejects the worktree argument', () {
      final error = checkUnknownArgs(
        {
          'project_dir': repo,
          'operation': 'worktree-merge',
          'branch': 'feat-x',
          'worktree': 'feat-x',
        },
        'worktree-merge',
        gitAllowedArgsByOperation['worktree-merge']!,
      );
      expect(error, isNotNull);
    });
  });

  group('success', () {
    test('base unchanged: Phase A skipped, merge commit in main', () async {
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');

      final text = await merge();

      expect(text, contains('Phase A: skipped'));
      expect(text, contains('Phase B: merged feat-x into master'));
      expect(text, contains("Merge branch 'feat-x'"));
      expect(text, contains('Worktree .worktrees/feat-x still exists'));
      expect(await parentCount('HEAD'), 2);
      expect(await git(['rev-parse', '--abbrev-ref', 'HEAD']), 'master');
      expect(await readFile(repo, 'b.txt'), 'b\n');
      expect(await git(['status', '--porcelain']), isEmpty);
      // Worktree and branch are kept.
      expect(Directory(wt).existsSync(), isTrue);
      await git(['show-ref', '--verify', 'refs/heads/feat-x']);
      expect(await git(['worktree', 'list']), contains('feat-x'));
    });

    test('base advanced: sync merge in worktree, then merge in main', () async {
      await commitFile(repo, 'c.txt', 'c\n', 'Add c on master');
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');

      final text = await merge();

      expect(
        text,
        contains('Phase A: merged 1 commit(s) from master into feat-x'),
      );
      expect(text, contains('Phase B: merged feat-x into master'));
      expect(await parentCount('feat-x'), 2);
      expect(
        await git(['log', '-1', '--format=%s', 'feat-x']),
        "Merge branch 'master' into feat-x",
      );
      expect(await parentCount('HEAD'), 2);
      expect(await readFile(repo, 'b.txt'), 'b\n');
      expect(await readFile(repo, 'c.txt'), 'c\n');
      expect(await readFile(wt, 'c.txt'), 'c\n');
      expect(await git(['status', '--porcelain']), isEmpty);
    });

    test('works when called from the worktree checkout', () async {
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');

      final text = await merge(gitRoot: wt);

      expect(text, contains('Phase B: merged feat-x into master'));
      expect(await readFile(repo, 'b.txt'), 'b\n');
    });

    test('untracked file in main does not block', () async {
      await writeFile(repo, 'notes.txt', 'notes\n');
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');

      final text = await merge();

      expect(text, contains('Phase B: merged feat-x into master'));
      expect(await readFile(repo, 'b.txt'), 'b\n');
      expect(await readFile(repo, 'notes.txt'), 'notes\n');
      expect(await git(['status', '--porcelain']), '?? notes.txt');
    });
  });

  group('conflicts', () {
    test('stay in the worktree; second call refuses; abort clears', () async {
      await createConflict();
      final before = await mainState();

      final text = await merge();

      expect(text, contains('Phase A stopped'));
      expect(text, contains('The main checkout was not touched'));
      expect(text, contains('.worktrees/feat-x/a.txt'));
      expect(text, contains('worktree=feat-x'));
      expect(text, contains('abort=true'));
      expect(await mainState(), before);
      expect(await hasMergeHead(wt), isTrue);

      final again = await merge();
      expect(again, contains('merge or rebase is in progress'));
      expect(again, contains('.worktrees/feat-x/a.txt'));
      expect(again, contains('abort=true'));
      expect(await mainState(), before);

      final aborted = await merge(abort: true);
      expect(aborted, contains('Aborted merge in worktree feat-x'));
      expect(await hasMergeHead(wt), isFalse);
      expect(await git(['status', '--porcelain'], cwd: wt), isEmpty);
      expect(await readFile(wt, 'a.txt'), 'branch\n');
      expect(await mainState(), before);

      expect(
        await merge(abort: true),
        contains('No merge in progress in worktree feat-x'),
      );
    });

    test('resolved and committed in the worktree, then lands', () async {
      await createConflict();
      expect(await merge(), contains('Phase A stopped'));

      await writeFile(wt, 'a.txt', 'resolved\n');
      await git(['add', 'a.txt'], cwd: wt);
      await git(['commit', '--no-gpg-sign', '--no-edit'], cwd: wt);

      final text = await merge();

      expect(text, contains('Phase A: skipped'));
      expect(text, contains('Phase B: merged feat-x into master'));
      expect(await readFile(repo, 'a.txt'), 'resolved\n');
      expect(await parentCount('HEAD'), 2);
      expect(await git(['status', '--porcelain']), isEmpty);
    });
  });

  group('refusals', () {
    test('dirty worktree', () async {
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');
      await writeFile(wt, 'b.txt', 'changed\n');
      final before = await mainState();

      final text = await merge();

      expect(text, contains('worktree .worktrees/feat-x has uncommitted'));
      expect(await mainState(), before);
      expect(await readFile(wt, 'b.txt'), 'changed\n');
    });

    test('tracked change in the main checkout', () async {
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');
      await writeFile(repo, 'a.txt', 'dirty\n');
      final before = await mainState();

      final text = await merge();

      expect(text, contains('main checkout'));
      expect(text, contains('uncommitted changes'));
      expect(text, contains('a.txt'));
      expect(await mainState(), before);
      expect(File(p.join(repo, 'b.txt')).existsSync(), isFalse);
    });

    test('merge in progress in the main checkout', () async {
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');
      await git(['branch', 'other']);
      await git(['worktree', 'add', p.join(tempDir.path, 'other'), 'other']);
      await commitFile(
        p.join(tempDir.path, 'other'),
        'a.txt',
        'other\n',
        'Change a on other',
      );
      await commitFile(repo, 'a.txt', 'main\n', 'Change a on master');
      final conflicted = await rawGit(['merge', '--no-ff', 'other']);
      expect(conflicted.exitCode, isNot(0));
      expect(await hasMergeHead(repo), isTrue);

      final text = await merge();

      expect(text, contains('merge or rebase is in progress in the main'));
      expect(await hasMergeHead(repo), isTrue);
      expect(File(p.join(repo, 'b.txt')).existsSync(), isFalse);
    });

    test('into that is not checked out in main', () async {
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');
      await git(['branch', 'develop']);

      final text = await merge(into: 'develop');

      expect(
        text,
        contains(
          'Base "develop" must be checked out in the main checkout '
          '(currently "master")',
        ),
      );
      expect(await git(['rev-parse', '--abbrev-ref', 'HEAD']), 'master');
    });

    test('explicit into equal to main branch is accepted', () async {
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');

      final text = await merge(into: 'master');

      expect(text, contains('Phase B: merged feat-x into master'));
    });

    test('detached HEAD in main', () async {
      await commitFile(wt, 'b.txt', 'b\n', 'Add b');
      await git(['checkout', '--detach']);
      final head = await git(['rev-parse', 'HEAD']);

      final text = await merge();

      expect(text, contains('detached HEAD'));
      expect(await git(['rev-parse', 'HEAD']), head);
      expect(await git(['rev-parse', '--abbrev-ref', 'HEAD']), 'HEAD');
    });

    test('unknown branch', () async {
      expect(
        await merge(branch: 'nope'),
        contains('No worktree for branch "nope". Use worktree-list.'),
      );
    });

    test('branch without a worktree', () async {
      await git(['branch', 'loose']);
      expect(
        await merge(branch: 'loose'),
        contains('No worktree for branch "loose"'),
      );
    });

    test('branch equal to into', () async {
      expect(
        await merge(into: 'feat-x'),
        contains('branch and into are both "feat-x"'),
      );
    });

    test('missing branch', () async {
      expect(await merge(branch: null), startsWith('Error'));
    });
  });

  group('nothing to merge', () {
    test('no new commits on the branch', () async {
      final head = await git(['rev-parse', 'HEAD']);
      expect(await merge(), contains('Nothing to merge'));
      expect(await git(['rev-parse', 'HEAD']), head);
    });

    test('base advanced but branch has no own commits', () async {
      await commitFile(repo, 'c.txt', 'c\n', 'Add c on master');
      final featX = await git(['rev-parse', 'feat-x']);

      expect(await merge(), contains('Nothing to merge'));
      expect(await git(['rev-parse', 'feat-x']), featX);
    });

    test('branch holds only a sync merge', () async {
      await commitFile(repo, 'c.txt', 'c\n', 'Add c on master');
      await git(['merge', '--no-ff', '--no-edit', 'master'], cwd: wt);
      final head = await git(['rev-parse', 'HEAD']);

      expect(await merge(), contains('Nothing to merge'));
      expect(await git(['rev-parse', 'HEAD']), head);
    });
  });
}
