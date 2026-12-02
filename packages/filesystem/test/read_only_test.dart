@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:jhsware_code_shared_libs/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// End-to-end tests of `filesystem --read-only` against a real server
/// process: what tools/list shows, writing operations refused, dot-paths
/// and symbolic links as decided for Architect (integrations §5.1).
void main() {
  late Directory tmp;
  late String project;
  late String outside;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('filesystem_read_only_');
    project = p.join(tmp.path, 'project');
    outside = p.join(tmp.path, 'outside');
    void write(String path, String content) => File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    write(p.join(project, 'lib', 'a.dart'), 'needle inside\n');
    write(p.join(project, '.github', 'workflows', 'ci.yml'), 'needle ci\n');
    write(p.join(project, '.git', 'config'), 'needle git\n');
    write(p.join(project, '.worktrees', 'x', 'file.txt'), 'needle wt\n');
    write(p.join(outside, 'secret.txt'), 'needle secret\n');
    Link(p.join(project, 'out_file')).createSync(
      p.join(outside, 'secret.txt'),
    );
    Link(p.join(project, 'out_dir')).createSync(outside);
    Link(p.join(project, 'in_link')).createSync(
      p.join(project, 'lib', 'a.dart'),
    );
  });

  tearDownAll(() => tmp.deleteSync(recursive: true));

  Future<(Process, McpStdioTestClient)> startServer(List<String> flags) async {
    final server = await Process.start(Platform.resolvedExecutable, [
      'bin/filesystem_mcp.dart',
      ...flags,
      '--project-dir=$project',
    ]);
    final client = McpStdioTestClient(server);
    await client.initialize(clientName: 'read-only-test');
    return (server, client);
  }

  group('with --read-only', () {
    late Process server;
    late McpStdioTestClient client;

    setUpAll(() async {
      (server, client) = await startServer(['--read-only']);
    });

    tearDownAll(() => server.kill());

    Future<String> call(String operation, [Map<String, dynamic>? more]) =>
        client.callTool('filesystem', {
          'project_dir': project,
          'operation': operation,
          ...?more,
        });

    test('tools/list shows exactly the four reading operations', () async {
      expect(await client.operationEnum('filesystem'), [
        'list-content',
        'read-file',
        'read-files',
        'search-text',
      ]);
      final tool = await client.describeTool('filesystem');
      final description = tool['description'] as String;
      for (final word in [
        'create-directory',
        'create-file',
        'edit-file',
        'extract',
        'Git worktrees',
      ]) {
        expect(description, isNot(contains(word)));
      }
      final properties =
          (tool['inputSchema'] as Map)['properties'] as Map<String, dynamic>;
      expect(properties.keys.toSet(), {
        'project_dir',
        'operation',
        'path',
        'pattern',
        'file-pattern',
        'case-sensitive',
        'startLine',
        'endLine',
      });
    });

    // A writing operation is not in the schema enum, so the MCP layer
    // refuses it (JSON-RPC error); the tool's own check is the fallback.
    final refused = anyOf(
      startsWith('JSON-RPC error'),
      contains('started with --read-only'),
    );

    test('writing operations are refused and nothing is written', () async {
      final created = await call('create-file', {
        'path': 'new.txt',
        'content': 'x',
      });
      expect(created, refused);
      expect(File(p.join(project, 'new.txt')).existsSync(), isFalse);

      final edited = await call('edit-file', {
        'path': 'lib/a.dart',
        'content': 'changed',
        'overwrite': true,
      });
      expect(edited, refused);
      expect(
        File(p.join(project, 'lib', 'a.dart')).readAsStringSync(),
        'needle inside\n',
      );

      final dir = await call('create-directory', {'path': 'newdir'});
      expect(dir, refused);
      expect(Directory(p.join(project, 'newdir')).existsSync(), isFalse);

      final extracted = await call('extract', {
        'path': 'lib/a.dart',
        'destination': 'copy.dart',
        'startLine': 1,
        'endLine': 1,
      });
      expect(extracted, refused);
      expect(File(p.join(project, 'copy.dart')).existsSync(), isFalse);
    });

    test('.github/workflows/ci.yml is readable', () async {
      final text = await call('read-file', {
        'path': '.github/workflows/ci.yml',
      });
      expect(text, contains('needle ci'));
    });

    test('.git and .worktrees are not readable', () async {
      final git = await call('read-file', {'path': '.git/config'});
      expect(git, startsWith('Error'));
      expect(git, isNot(contains('needle git')));
      final wt = await call('read-file', {'path': '.worktrees/x/file.txt'});
      expect(wt, startsWith('Error'));
      expect(wt, isNot(contains('needle wt')));
    });

    test('read-file refuses links out of the project', () async {
      final file = await call('read-file', {'path': 'out_file'});
      expect(file, contains('links outside the project are not followed'));
      expect(file, isNot(contains('needle secret')));
      final below = await call('read-file', {'path': 'out_dir/secret.txt'});
      expect(below, contains('links outside the project are not followed'));
      expect(below, isNot(contains('needle secret')));
    });

    test('read-files refuses a link out and reads the rest', () async {
      final text = await call('read-files', {'path': 'out_file,lib/a.dart'});
      expect(text, contains('out_file: Error'));
      expect(text, isNot(contains('needle secret')));
      expect(text, contains('needle inside'));
    });

    test('a link to a file inside the project is readable', () async {
      expect(
        await call('read-file', {'path': 'in_link'}),
        contains('needle inside'),
      );
    });

    test('list-content shows dot-paths, hides .git, does not follow links '
        'out', () async {
      final text = await call('list-content', {'path': '.'});
      expect(text, contains('.github/workflows/ci.yml'));
      expect(text, isNot(contains('.git/config')));
      expect(text, isNot(contains('.worktrees')));
      expect(text, contains('out_dir -- type: link (not followed'));
      expect(text, contains('out_file -- type: link (not followed'));
      expect(text, isNot(contains('secret.txt')));
      expect(text, contains('in_link -- size:'));

      final out = await call('list-content', {'path': 'out_dir'});
      expect(out, contains('links outside the project are not followed'));
      expect(out, isNot(contains('secret.txt')));
    });

    test('search-text takes an option-like pattern as a pattern', () async {
      // As an option, -f would read patterns from a file outside the
      // project (here "needle", which matches project files); as a
      // pattern it matches nothing.
      final patterns = p.join(outside, 'patterns.txt');
      File(patterns).writeAsStringSync('needle\n');
      final text = await call('search-text', {
        'path': '.',
        'pattern': '-f$patterns',
      });
      expect(text, '[]');
    });

    test('search-text finds dot-paths, never .git or links out', () async {
      final text = await call('search-text', {
        'path': '.',
        'pattern': 'needle',
      });
      expect(text, contains('lib/a.dart'));
      expect(text, contains('.github/workflows/ci.yml'));
      expect(text, isNot(contains('needle git')));
      expect(text, isNot(contains('needle wt')));
      expect(text, isNot(contains('needle secret')));

      final out = await call('search-text', {
        'path': 'out_dir',
        'pattern': 'needle',
      });
      expect(out, contains('links outside the project are not followed'));
      expect(out, isNot(contains('needle secret')));
    });
  });

  test('--help documents --read-only', () async {
    final result = await Process.run(Platform.resolvedExecutable, [
      'bin/filesystem_mcp.dart',
      '--help',
    ]);
    expect(result.exitCode, 0);
    expect(result.stderr, contains('--read-only'));
  });

  group('without --read-only', () {
    late Process server;
    late McpStdioTestClient client;

    setUpAll(() async {
      (server, client) = await startServer([]);
    });

    tearDownAll(() => server.kill());

    test('tools/list still shows all eight operations', () async {
      expect(await client.operationEnum('filesystem'), hasLength(8));
      final tool = await client.describeTool('filesystem');
      expect(tool['description'], contains('Git worktrees'));
      final properties =
          (tool['inputSchema'] as Map)['properties'] as Map<String, dynamic>;
      expect(properties, contains('content'));
      expect(properties, contains('overwrite'));
    });

    test('dot-paths stay hidden', () async {
      final text = await client.callTool('filesystem', {
        'project_dir': project,
        'operation': 'read-file',
        'path': '.github/workflows/ci.yml',
      });
      expect(text, contains('No hidden files or directories allowed'));
    });
  });
}
