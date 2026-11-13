import 'dart:io';

import 'package:jhsware_code_git/git_mcp.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Tests for the `worktree-remove` operation.
///
/// Each test uses a real temporary repository with an initial commit on
/// `main`. Worktrees are created with worktree-create, so the excludes and
/// the config copy are the real ones.
void main() {
  late Directory tempDir;
  late String repo;

  Future<ProcessResult> rawGit(List<String> args, {String? cwd}) =>
      Process.run('git', args, workingDirectory: cwd ?? repo);

  Future<String> git(List<String> args, {String? cwd}) async {
    final result = await rawGit(args, cwd: cwd);
    expect(result.exitCode, 0, reason: 'git $args: ${result.stderr}');
    return (result.stdout as String).trim();
  }

  Future<void> commitFile(String root, String rel, String content) async {
    final file = File(p.join(root, rel));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
    await git(['add', rel], cwd: root);
    await git(['commit', '--no-gpg-sign', '-m', 'change $rel'], cwd: root);
  }

  WorktreeOperations opsFor(String checkout, {String? project}) =>
      WorktreeOperations(
        workingDir: Directory(checkout),
        projectDir: Directory(project ?? checkout),
        allowedPaths: [project ?? checkout],
      );

  String wtPath(String slug) => p.join(repo, '.worktrees', slug);

  Future<String> create(String branch) async {
    final result = await opsFor(repo).worktreeCreate(branch, null);
    final text = (result.content.first as TextContent).text;
    expect(text, contains('Created worktree for branch $branch'));
    return wtPath(slugifyBranch(branch));
  }

  Future<String> remove(
    String? branch, {
    bool deleteBranch = false,
    String? checkout,
    String? project,
  }) async {
    final result = await opsFor(
      checkout ?? repo,
      project: project,
    ).worktreeRemove(branch, deleteBranch: deleteBranch);
    return (result.content.first as TextContent).text;
  }

  Future<String> porcelain() => git(['worktree', 'list', '--porcelain']);

  Future<bool> branchExists(String branch) async =>
      (await git(['branch', '--list', branch])).isNotEmpty;

  /// The worktree at [wt] and its registration are untouched.
  Future<void> expectKept(String wt) async {
    expect(Directory(wt).existsSync(), isTrue);
    expect(findWorktree(await listWorktrees(Directory(repo)), wt), isNotNull);
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('git_wt_remove_');
    repo = p.join(tempDir.path, 'repo');
    await Directory(repo).create();
    await git(['init', '--initial-branch=main']);
    await git(['config', 'user.email', 'test@example.com']);
    await git(['config', 'user.name', 'Test User']);
    await git(['config', 'commit.gpgsign', 'false']);
    await commitFile(repo, 'a.txt', 'a\n');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('definition', () {
    test('registers worktree-remove with branch and delete_branch', () {
      expect(gitValidOperations, contains('worktree-remove'));
      expect(gitAllowedArgsByOperation['worktree-remove'], {
        'project_dir',
        'operation',
        'branch',
        'delete_branch',
      });
      expect(gitToolDescription, contains('- worktree-remove: '));
      final properties =
          gitToolInputSchema.toJson()['properties'] as Map<String, dynamic>;
      expect(properties.keys, contains('delete_branch'));
    });

    test('rejects force and worktree arguments', () {
      for (final extra in ['force', 'worktree']) {
        final error = checkUnknownArgs(
          {
            'project_dir': repo,
            'operation': 'worktree-remove',
            'branch': 'feat',
            extra: true,
          },
          'worktree-remove',
          gitAllowedArgsByOperation['worktree-remove']!,
        );
        expect(error, isNotNull, reason: extra);
      }
    });
  });

  group('removal', () {
    test('removes a clean worktree and keeps the branch', () async {
      final wt = await create('feat/x');

      final text = await remove('feat/x');
      expect(text, 'Removed worktree .worktrees/feat-x (branch feat/x)');
      expect(Directory(wt).existsSync(), isFalse);
      expect(await porcelain(), isNot(contains('.worktrees/feat-x')));
      expect(await branchExists('feat/x'), isTrue);
    });

    test('ignores the excluded config copy and .fvm link', () async {
      const config = 'allowed_paths:\n  git:\n    - lib\n';
      await File(p.join(repo, 'jhsware-code.yaml')).writeAsString(config);
      final fvm = Directory(p.join(repo, '.fvm'));
      await fvm.create();
      final fvmConfig = File(p.join(fvm.path, 'fvm_config.json'));
      await fvmConfig.writeAsString('{}');

      final wt = await create('cfg');
      expect(File(p.join(wt, 'jhsware-code.yaml')).existsSync(), isTrue);
      expect(FileSystemEntity.isLinkSync(p.join(wt, '.fvm')), isTrue);

      final text = await remove('cfg');
      expect(text, startsWith('Removed worktree .worktrees/cfg'));
      expect(Directory(wt).existsSync(), isFalse);
      // The link was removed, not followed: the original SDK pin is intact.
      expect(await fvmConfig.readAsString(), '{}');
      expect(
        await File(p.join(repo, 'jhsware-code.yaml')).readAsString(),
        config,
      );
    });

    test('delete_branch deletes a merged branch', () async {
      final wt = await create('done');
      await commitFile(wt, 'b.txt', 'b\n');
      await git(['merge', '--no-ff', '--no-edit', 'done']);

      final text = await remove('done', deleteBranch: true);
      expect(text, contains('Removed worktree .worktrees/done (branch done)'));
      expect(text, contains('Deleted branch done'));
      expect(Directory(wt).existsSync(), isFalse);
      expect(await branchExists('done'), isFalse);
    });

    test('delete_branch keeps an unmerged branch', () async {
      final wt = await create('wip');
      await commitFile(wt, 'b.txt', 'b\n');
      final head = await git(['rev-parse', 'wip']);

      final text = await remove('wip', deleteBranch: true);
      expect(text, contains('Removed worktree .worktrees/wip (branch wip)'));
      expect(
        text,
        contains('Branch wip kept: not fully merged (git branch -d refused).'),
      );
      expect(Directory(wt).existsSync(), isFalse);
      expect(await git(['rev-parse', 'wip']), head);
    });

    test('prunes a worktree whose directory is gone', () async {
      final wt = await create('gone');
      await Directory(wt).delete(recursive: true);

      final text = await remove('gone', deleteBranch: true);
      expect(text, contains('Worktree directory was already gone'));
      expect(text, contains('pruned stale entry'));
      expect(text, contains('Deleted branch gone'));
      expect(await porcelain(), isNot(contains('.worktrees/gone')));
      expect(await branchExists('gone'), isFalse);
    });
  });

  group('refusals', () {
    test('a modified tracked file', () async {
      final wt = await create('dirty');
      await File(p.join(wt, 'a.txt')).writeAsString('changed\n');

      final text = await remove('dirty', deleteBranch: true);
      expect(text, startsWith('Error: worktree .worktrees/dirty has '));
      expect(text, contains('uncommitted changes'));
      expect(text, contains(' M a.txt'));
      expect(text, isNot(contains('delete')));
      await expectKept(wt);
      expect(await File(p.join(wt, 'a.txt')).readAsString(), 'changed\n');
      expect(await branchExists('dirty'), isTrue);
    });

    test('an untracked file', () async {
      final wt = await create('untracked');
      final file = File(p.join(wt, 'new.txt'));
      await file.writeAsString('new\n');

      final text = await remove('untracked');
      expect(text, contains('uncommitted changes'));
      expect(text, contains('?? new.txt'));
      await expectKept(wt);
      expect(file.existsSync(), isTrue);
    });

    test('lists at most 20 status lines', () async {
      final wt = await create('many');
      for (var i = 0; i < 25; i++) {
        await File(p.join(wt, 'f$i.txt')).writeAsString('$i');
      }

      final text = await remove('many');
      expect(text.split('\n').where((l) => l.startsWith('?? ')), hasLength(20));
      expect(text, contains('... and 5 more'));
      await expectKept(wt);
    });

    test('a merge in progress', () async {
      final wt = await create('conflict');
      await commitFile(repo, 'a.txt', 'main\n');
      await commitFile(wt, 'a.txt', 'branch\n');
      final merge = await rawGit(['merge', '--no-edit', 'main'], cwd: wt);
      expect(merge.exitCode, isNot(0));

      final text = await remove('conflict');
      expect(text, contains('a merge or rebase is in progress'));
      expect(text, contains('abort=true'));
      await expectKept(wt);
      expect(await hasMergeOrRebaseInProgress(wt), isTrue);
    });

    test('a locked worktree', () async {
      final wt = await create('locked');
      await git(['worktree', 'lock', wt]);

      final text = await remove('locked');
      expect(text, contains('is locked'));
      expect(text, contains('git worktree unlock'));
      await expectKept(wt);
    });

    test('the main worktree branch', () async {
      final text = await remove('main', deleteBranch: true);
      expect(text, contains('checked out in the main worktree'));
      expect(Directory(repo).existsSync(), isTrue);
      expect(await branchExists('main'), isTrue);
    });

    test('an unknown branch', () async {
      await git(['branch', 'plain']);
      final text = await remove('plain', deleteBranch: true);
      expect(text, 'Error: No worktree for branch "plain". Use worktree-list.');
      expect(await branchExists('plain'), isTrue);
    });

    test('a worktree outside .worktrees', () async {
      final outside = p.join(tempDir.path, 'outside');
      await git(['worktree', 'add', '-b', 'ext', outside]);

      final text = await remove('ext');
      expect(text, contains('not managed by the git tool'));
      expect(Directory(outside).existsSync(), isTrue);
    });

    test('a branch whose slug path holds another branch', () async {
      final wt = await create('a/b');
      final text = await remove('a-b');
      expect(text, contains('No worktree for branch "a-b"'));
      await expectKept(wt);
    });

    test('the worktree the session runs in', () async {
      final wt = await create('self');
      final sub = Directory(p.join(wt, 'sub'));
      await sub.create();

      for (final (checkout, project) in [
        (repo, wt),
        (repo, sub.path),
        (wt, wt),
        (wt, sub.path),
      ]) {
        final text = await remove('self', checkout: checkout, project: project);
        expect(
          text,
          contains('Cannot remove the worktree this session runs in'),
          reason: 'checkout=$checkout project=$project',
        );
        await expectKept(wt);
      }
    });

    test('the session guard matches symlink-resolved paths', () async {
      final wt = await create('linked');
      final link = Link(p.join(tempDir.path, 'via-link'));
      await link.create(wt);

      final text = await remove('linked', project: link.path);
      expect(text, contains('Cannot remove the worktree this session runs in'));
      await expectKept(wt);
    });

    test('a missing or invalid branch argument', () async {
      for (final branch in [null, '', '-d']) {
        final text = await remove(branch);
        expect(text, startsWith('Error:'), reason: '$branch');
        expect(text, contains('branch'), reason: '$branch');
      }
    });
  });
}
