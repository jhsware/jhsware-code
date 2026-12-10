import 'dart:io';

import 'package:jhsware_code_git/git_mcp.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:mcp_dart/mcp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Tests for the `worktree` argument of the working-tree operations.
///
/// Each test uses a real temporary repository with an initial commit on
/// `main` and a worktree for `feat-x` at `<repo>/.worktrees/feat-x`. The
/// operation classes are constructed from the resolved target, the same way
/// `_handleGit` does it.
void main() {
  late Directory tempDir;
  late String repo;
  late String wt;

  final noSigning = SigningInfo(
    sshAvailable: false,
    sshAgentHasKey: false,
    gpgAvailable: false,
    defaultMethod: 'none',
    gitSupportsSSH: true,
  );

  Future<String> git(List<String> args, {String? cwd}) async {
    final result = await Process.run(
      'git',
      args,
      workingDirectory: cwd ?? repo,
    );
    expect(result.exitCode, 0, reason: 'git $args: ${result.stderr}');
    return (result.stdout as String).trim();
  }

  Future<void> writeFile(String root, String rel, String content) async {
    final file = File(p.join(root, rel));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  /// HEAD, index, working tree status and a.txt of the main checkout.
  Future<List<String>> mainState() async => [
    await git(['rev-parse', 'HEAD']),
    await git(['rev-parse', '--abbrev-ref', 'HEAD']),
    await git(['status', '--porcelain', '-uall']),
    await git(['diff', '--cached']),
    await File(p.join(repo, 'a.txt')).readAsString(),
  ];

  Future<({WorktreeTarget? target, String? error})> resolve({
    String branch = 'feat-x',
    String? gitRoot,
    String? project,
    List<String>? allowed,
  }) => resolveWorktreeTarget(
    gitRoot: gitRoot ?? repo,
    projectDir: project ?? repo,
    allowedPaths: allowed ?? [project ?? repo],
    branch: branch,
  );

  Future<WorktreeTarget> target({
    String? project,
    List<String>? allowed,
  }) async {
    final resolved = await resolve(project: project, allowed: allowed);
    expect(resolved.error, isNull);
    return resolved.target!;
  }

  GitOperations gitOps(WorktreeTarget t) => GitOperations(
    workingDir: t.workingDir,
    projectDir: t.projectDir,
    allowedPaths: t.allowedPaths,
  );

  StagingOperations stagingOps(WorktreeTarget t) => StagingOperations(
    workingDir: t.workingDir,
    projectDir: t.projectDir,
    allowedPaths: t.allowedPaths,
  );

  String text(CallToolResult result) =>
      (result.content.first as TextContent).text;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('git_wt_target_');
    repo = p.join(tempDir.path, 'repo');
    wt = p.join(repo, '.worktrees', 'feat-x');
    await Directory(repo).create();
    await git(['init', '--initial-branch=main']);
    await git(['config', 'user.email', 'test@example.com']);
    await git(['config', 'user.name', 'Test User']);
    await git(['config', 'commit.gpgsign', 'false']);
    await writeFile(repo, 'a.txt', 'a\n');
    await git(['add', 'a.txt']);
    await git(['commit', '--no-gpg-sign', '-m', 'Initial commit']);
    await File(
      p.join(repo, '.git', 'info', 'exclude'),
    ).writeAsString('/.worktrees/\n', mode: FileMode.append);
    await git(['worktree', 'add', '-b', 'feat-x', wt]);
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('resolveWorktreeTarget', () {
    test('maps the project and allowed paths into the worktree', () async {
      final t = await target();

      expect(t.workingDir.path, wt);
      expect(t.projectDir.path, wt);
      expect(t.allowedPaths, [wt]);
      expect(t.branch, 'feat-x');
      expect(t.relPath, '.worktrees/feat-x');
      expect(worktreeResultLine(t), '[worktree feat-x: .worktrees/feat-x]');
    });

    test('remaps sub-paths and drops allowed paths outside the repo', () async {
      final t = await target(
        allowed: [p.join(repo, 'lib'), p.join(tempDir.path, 'elsewhere')],
      );
      expect(t.allowedPaths, [p.join(wt, 'lib')]);
    });

    test(
      'a sub-folder project maps to the same folder in the worktree',
      () async {
        final pkg = p.join(repo, 'pkg');
        final t = await target(project: pkg, allowed: [pkg]);
        expect(t.workingDir.path, wt);
        expect(t.projectDir.path, p.join(wt, 'pkg'));
        expect(t.allowedPaths, [p.join(wt, 'pkg')]);
      },
    );

    test('refuses an unknown branch', () async {
      final r = await resolve(branch: 'nope');
      expect(r.target, isNull);
      expect(r.error, contains('No worktree for branch "nope"'));
      expect(r.error, contains('worktree-list'));
      expect(r.error, contains('worktree-create'));
    });

    test('refuses a branch without a worktree', () async {
      await git(['branch', 'other']);
      final r = await resolve(branch: 'other');
      expect(r.target, isNull);
      expect(r.error, contains('No worktree for branch "other"'));
      expect(r.error, contains('worktree-create'));
    });

    test('refuses the branch of the main checkout', () async {
      final r = await resolve(branch: 'main');
      expect(r.target, isNull);
      expect(r.error, contains('checked out in the main checkout'));
      expect(r.error, contains('worktree-list'));
    });

    test('refuses when project_dir is a worktree', () async {
      final r = await resolve(gitRoot: wt, project: wt);
      expect(r.target, isNull);
      expect(r.error, contains('only be used when project_dir is the main'));

      final nested = await resolve(project: p.join(wt, 'pkg'));
      expect(nested.target, isNull);
      expect(nested.error, contains('this session already runs in a worktree'));
    });

    test('refuses a worktree with a different branch for the slug', () async {
      await git(['worktree', 'add', '-b', 'feat/y', '.worktrees/feat-y']);
      final r = await resolve(branch: 'feat-y');
      expect(r.target, isNull);
      expect(r.error, contains('branch "feat/y" checked out, not "feat-y"'));
      expect(r.error, contains('worktree-list'));
    });

    test('refuses a directory that is not a registered worktree', () async {
      await Directory(p.join(repo, '.worktrees', 'ghost')).create();
      final r = await resolve(branch: 'ghost');
      expect(r.target, isNull);
      expect(r.error, contains('.worktrees/ghost is not a registered git'));
    });

    test('refuses branch names without a usable slug', () async {
      for (final branch in ['///', '..']) {
        final r = await resolve(branch: branch);
        expect(r.target, isNull, reason: branch);
        expect(r.error, isNotNull, reason: branch);
      }
    });
  });

  group('operations in the worktree', () {
    test(
      'status, add, diff, commit and log leave the main checkout alone',
      () async {
        final before = await mainState();
        final t = await target();
        await writeFile(wt, 'a.txt', 'changed\n');
        await writeFile(wt, 'new.txt', 'new\n');

        final status = text(await gitOps(t).status());
        expect(status, contains('feat-x'));
        expect(status, contains('a.txt'));
        expect(status, contains('new.txt'));

        final added = text(await stagingOps(t).add(['a.txt', 'new.txt']));
        expect(added, contains('Staged files: a.txt, new.txt'));

        final diff = text(await gitOps(t).diff());
        expect(diff, contains('=== Staged changes ==='));
        expect(diff, contains('+changed'));

        final commit = CommitOperations(
          workingDir: t.workingDir,
          signingInfo: noSigning,
        );
        final committed = text(await commit.commit('wt commit', sign: 'auto'));
        expect(committed, startsWith('Committed: wt commit'));

        expect(await git(['log', '-1', '--format=%s', 'feat-x']), 'wt commit');
        expect(text(await gitOps(t).log(5)), contains('wt commit'));
        expect(await git(['status', '--porcelain'], cwd: wt), isEmpty);

        expect(await mainState(), before);
        expect(await File(p.join(repo, 'a.txt')).readAsString(), 'a\n');
        expect(
          await git(['log', '-1', '--format=%s', 'main']),
          'Initial commit',
        );
      },
    );

    test('unstage only changes the worktree index', () async {
      await writeFile(wt, 'new.txt', 'new\n');
      await git(['add', 'new.txt'], cwd: wt);
      final before = await mainState();
      final t = await target();

      final unstaged = text(await stagingOps(t).unstage(['new.txt']));

      expect(unstaged, 'Unstaged files: new.txt');
      expect(await git(['status', '--porcelain'], cwd: wt), '?? new.txt');
      expect(await mainState(), before);
    });

    test('remapped allowed paths are enforced', () async {
      final t = await target(allowed: [p.join(repo, 'lib')]);
      await writeFile(wt, 'lib/a.txt', 'a\n');
      await writeFile(wt, 'secret/b.txt', 'b\n');

      final ok = text(await stagingOps(t).add(['lib/a.txt']));
      expect(ok, contains('Staged files: lib/a.txt'));

      final denied = text(await stagingOps(t).add(['secret/b.txt']));
      expect(denied, startsWith('Error: '));
      expect(denied, contains('Denied: secret/b.txt'));

      final status = await git(['status', '--porcelain', '-uall'], cwd: wt);
      expect(status, contains('A  lib/a.txt'));
      expect(status, contains('?? secret/b.txt'));
    });

    test(
      'relative paths resolve against the project inside the worktree',
      () async {
        final pkg = p.join(repo, 'pkg');
        final t = await target(project: pkg, allowed: [pkg]);
        await writeFile(wt, 'pkg/x.txt', 'x\n');

        final added = text(await stagingOps(t).add(['x.txt']));

        expect(added, contains('Staged files: x.txt'));
        final status = await git(['status', '--porcelain', '-uall'], cwd: wt);
        expect(status, contains('A  pkg/x.txt'));
        expect(await git(['status', '--porcelain', '-uall']), isEmpty);
      },
    );
  });

  group('tool definition', () {
    Map<String, dynamic> argsFor(String operation) => {
      'project_dir': '/repo',
      'operation': operation,
      'worktree': 'feat-x',
    };

    test('worktree is in the input schema', () {
      final properties =
          gitToolInputSchema.toJson()['properties'] as Map<String, dynamic>;
      final worktree = properties['worktree'] as Map<String, dynamic>;
      expect(
        worktree['description'],
        contains(
          'status, add, unstage, commit, diff, log, merge, stash, '
          'stash-apply, stash-pop, tag-create',
        ),
      );
    });

    test('accepted by the working-tree operations only', () {
      for (final operation in gitValidOperations) {
        final error = checkUnknownArgs(
          argsFor(operation),
          operation,
          gitAllowedArgsByOperation[operation]!,
        );
        if (gitWorktreeTargetOperations.contains(operation)) {
          expect(error, isNull, reason: operation);
        } else {
          expect(error, isNotNull, reason: operation);
        }
      }
    });

    test('branch-create and branch-switch reject worktree', () {
      for (final operation in ['branch-create', 'branch-switch']) {
        final error = checkUnknownArgs(
          {...argsFor(operation), 'branch': 'b'},
          operation,
          gitAllowedArgsByOperation[operation]!,
        );
        expect(
          text(error!),
          contains('Unknown argument(s) for $operation: worktree'),
        );
      }
    });
  });

  group('prefixResult', () {
    const line = '[worktree feat-x: .worktrees/feat-x]';

    test('keeps the original text after the worktree line', () {
      final result = prefixResult(textResult('line 1\nline 2'), line);
      expect(text(result), '$line\nline 1\nline 2');
    });

    test('keeps isError and structured content', () {
      final original = CallToolResult.fromJson({
        'content': [
          {'type': 'text', 'text': 'boom'},
        ],
        'isError': true,
        'structuredContent': {'a': 1},
      });

      final json = prefixResult(original, line).toJson();

      expect(json['isError'], isTrue);
      expect(json['structuredContent'], {'a': 1});
      expect(text(prefixResult(original, line)), '$line\nboom');
    });

    test('adds the line when there is no text content', () {
      final result = prefixResult(
        CallToolResult.fromJson({'content': []}),
        line,
      );
      expect(result.content, hasLength(1));
      expect(text(result), line);
    });
  });
}
