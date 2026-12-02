@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:jhsware_code_git/git_mcp.dart';
import 'package:jhsware_code_shared_libs/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// `git --read-only`: what tools/list shows, writing operations refused,
/// and every git command hardened so that a hostile repository (committed
/// hooks, an fsmonitor, an external diff driver, a text conversion) runs
/// nothing. Each hostile set-up is shown to fire in an unguarded control.
void main() {
  group('hardenedGitArgs', () {
    const prefix = [
      '-c',
      'core.hooksPath=/dev/null',
      '-c',
      'core.fsmonitor=false',
      '--no-optional-locks',
    ];

    test('status gets the global options', () {
      expect(hardenedGitArgs(['status', '--short']), [
        ...prefix,
        'status',
        '--short',
      ]);
    });

    test('diff and log also get --no-ext-diff --no-textconv', () {
      expect(hardenedGitArgs(['diff', 'main']), [
        ...prefix,
        'diff',
        '--no-ext-diff',
        '--no-textconv',
        'main',
      ]);
      expect(hardenedGitArgs(['log', '-n', '3']), [
        ...prefix,
        'log',
        '--no-ext-diff',
        '--no-textconv',
        '-n',
        '3',
      ]);
    });
  });

  group('read-only git environment', () {
    tearDown(() => setReadOnlyGit(false));

    test('GIT_LFS_SKIP_SMUDGE=1 only in read-only mode', () async {
      expect(
        (await buildGitEnvironment())['GIT_LFS_SKIP_SMUDGE'],
        Platform.environment['GIT_LFS_SKIP_SMUDGE'],
      );
      setReadOnlyGit(true);
      final env = await buildGitEnvironment();
      expect(env['GIT_LFS_SKIP_SMUDGE'], '1');
      expect(env['GIT_OPTIONAL_LOCKS'], '0');
    });
  });

  group('git_mcp --read-only on a hostile repository', () {
    late Directory tmp;
    late String repo;
    late String markers;
    late Process server;
    late McpStdioTestClient client;

    Future<String> git(List<String> args) async {
      final r = await Process.run('git', args, workingDirectory: repo);
      if (r.exitCode != 0) throw StateError('git $args: ${r.stderr}');
      return r.stdout as String;
    }

    void script(String path, String body) {
      File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n$body\n');
      Process.runSync('chmod', ['+x', path]);
    }

    List<String> firedMarkers() =>
        Directory(markers).listSync().map((e) => p.basename(e.path)).toList()
          ..sort();

    void clearMarkers() {
      for (final marker in Directory(markers).listSync()) {
        marker.deleteSync();
      }
    }
    Future<String> call(String operation, [Map<String, dynamic>? more]) =>
        client.callTool('git', {
          'project_dir': repo,
          'operation': operation,
          ...?more,
        });

    setUpAll(() async {
      tmp = Directory.systemTemp.createTempSync('git_read_only_');
      repo = p.join(tmp.path, 'repo');
      markers = p.join(tmp.path, 'markers');
      Directory(repo).createSync();
      Directory(markers).createSync();

      await git(['init', '-q']);
      await git(['config', 'user.name', 'Test']);
      await git(['config', 'user.email', 'test@example.com']);
      await git(['config', 'commit.gpgsign', 'false']);

      // Committed project content that would run if git let it.
      for (final hook in [
        'post-index-change',
        'pre-commit',
        'post-commit',
        'post-checkout',
        'reference-transaction',
      ]) {
        script(p.join(repo, 'hooks', hook), 'touch "$markers/hook-$hook"');
      }
      script(
        p.join(repo, 'tools', 'fsmonitor.sh'),
        'touch "$markers/fsmonitor"',
      );
      script(p.join(repo, 'tools', 'extdiff.sh'), 'touch "$markers/extdiff"');
      script(
        p.join(repo, 'tools', 'textconv.sh'),
        'touch "$markers/textconv"\ncat "\$1"',
      );
      File(p.join(repo, '.gitattributes'))
          .writeAsStringSync('*.txt diff=extd\n*.md diff=tconv\n');
      File(p.join(repo, 'a.txt')).writeAsStringSync('one\n');
      File(p.join(repo, 'b.md')).writeAsStringSync('one\n');
      await git(['add', '-A']);
      await git(['commit', '-q', '-m', 'init']);
      await git(['branch', 'other']);

      // The developer's configuration, selected by committed files.
      await git(['config', 'core.hooksPath', p.join(repo, 'hooks')]);
      await git([
        'config',
        'core.fsmonitor',
        p.join(repo, 'tools', 'fsmonitor.sh'),
      ]);
      await git([
        'config',
        'diff.extd.command',
        p.join(repo, 'tools', 'extdiff.sh'),
      ]);
      await git([
        'config',
        'diff.tconv.textconv',
        p.join(repo, 'tools', 'textconv.sh'),
      ]);

      // Unstaged changes for diff, and a stale index stat that a plain
      // status would refresh by rewriting the index.
      File(p.join(repo, 'a.txt')).writeAsStringSync('two\n');
      File(p.join(repo, 'b.md')).writeAsStringSync('two\n');
      final gitattributes = File(p.join(repo, '.gitattributes'));
      gitattributes.setLastModifiedSync(
        gitattributes.lastModifiedSync().add(const Duration(hours: 1)),
      );

      server = await Process.start(Platform.resolvedExecutable, [
        'bin/git_mcp.dart',
        '--read-only',
        '--project-dir=$repo',
      ]);
      client = McpStdioTestClient(server);
      await client.initialize(clientName: 'git-read-only-test');
    });

    tearDownAll(() {
      server.kill();
      tmp.deleteSync(recursive: true);
    });

    test('tools/list shows exactly the nine reading operations', () async {
      expect(await client.operationEnum('git'), [
        'status',
        'branch-list',
        'stash-list',
        'tag-list',
        'remote-list',
        'worktree-list',
        'log',
        'diff',
        'signing-status',
      ]);
      final tool = await client.describeTool('git');
      final description = tool['description'] as String;
      for (final word in [
        '- commit:',
        '- merge:',
        '- branch-create:',
        '- worktree-create:',
        'worktree=',
      ]) {
        expect(description, isNot(contains(word)));
      }
      final properties =
          (tool['inputSchema'] as Map)['properties'] as Map<String, dynamic>;
      expect(properties.keys.toSet(), {
        'project_dir',
        'operation',
        'max_count',
        'target',
      });
    });

    test('writing operations are refused and the repository is unchanged',
        () async {
      final head = await git(['rev-parse', 'HEAD']);
      final branches = await git(['branch', '--format=%(refname:short)']);
      final refused = anyOf(
        startsWith('JSON-RPC error'),
        contains('started with --read-only'),
      );

      expect(await call('commit', {'message': 'x'}), refused);
      expect(await call('branch-create', {'branch': 'evil'}), refused);
      expect(await call('merge', {'branch': 'other'}), refused);
      expect(await call('branch-switch', {'branch': 'other'}), refused);

      expect(await git(['rev-parse', 'HEAD']), head);
      expect(await git(['branch', '--format=%(refname:short)']), branches);
      expect(firedMarkers(), isEmpty);
    });

    test('worktree= and option-like diff targets are refused', () async {
      expect(
        await call('status', {'worktree': 'other'}),
        anyOf(startsWith('JSON-RPC error'), contains('worktree')),
      );
      final out = p.join(tmp.path, 'out.txt');
      expect(
        await call('diff', {'target': '--output=$out'}),
        anyOf(startsWith('JSON-RPC error'), contains('not an option')),
      );
      expect(File(out).existsSync(), isFalse);
    });

    test('status runs no fsmonitor or hook and does not rewrite the index; '
        'an unguarded status does', () async {
      final indexFile = File(p.join(repo, '.git', 'index'));
      final indexBefore = indexFile.readAsBytesSync();

      expect(await call('status'), contains('a.txt'));
      expect(firedMarkers(), isEmpty);
      expect(indexFile.readAsBytesSync(), indexBefore);

      // Control: a plain status runs the fsmonitor and, refreshing the
      // stale stat, rewrites the index.
      await git(['status']);
      expect(firedMarkers(), contains('fsmonitor'));
      expect(indexFile.readAsBytesSync(), isNot(indexBefore));
      clearMarkers();
    });

    test('log, diff and the listings run no diff driver, text conversion, '
        'hook or fsmonitor; an unguarded diff does', () async {
      expect(await call('log'), contains('init'));
      expect(await call('diff'), contains('+two'));
      expect(await call('diff', {'target': 'HEAD'}), contains('+two'));
      expect(await call('branch-list'), contains('other'));
      expect(await call('worktree-list'), isNot(startsWith('Error')));
      expect(await call('stash-list'), isNot(startsWith('Error')));
      expect(await call('tag-list'), isNot(startsWith('Error')));
      expect(firedMarkers(), isEmpty);

      // Control: a plain diff runs the external driver and the textconv.
      await git(['diff']);
      expect(firedMarkers(), containsAll(['extdiff', 'textconv']));
      clearMarkers();
    });
  });

  test('--help documents --read-only', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'bin/git_mcp.dart',
      '--help',
    ]);
    expect(result.exitCode, 0);
    expect(result.stderr, contains('--read-only'));
  });

  group('git_mcp without --read-only', () {
    late Directory tmp;
    late Process server;
    late McpStdioTestClient client;

    setUpAll(() async {
      tmp = Directory.systemTemp.createTempSync('git_not_read_only_');
      Process.runSync('git', ['init', '-q'], workingDirectory: tmp.path);
      server = await Process.start(Platform.resolvedExecutable, [
        'bin/git_mcp.dart',
        '--project-dir=${tmp.path}',
      ]);
      client = McpStdioTestClient(server);
      await client.initialize(clientName: 'git-default-test');
    });

    tearDownAll(() {
      server.kill();
      tmp.deleteSync(recursive: true);
    });

    test('tools/list still shows every operation and worktree=', () async {
      expect(await client.operationEnum('git'), gitValidOperations);
      final tool = await client.describeTool('git');
      expect(tool['description'], gitToolDescription);
      final properties =
          (tool['inputSchema'] as Map)['properties'] as Map<String, dynamic>;
      expect(properties, contains('worktree'));
      expect(properties, contains('message'));
    });
  });
}
