import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:jhsware_code_shared_libs/shared_libs.dart';

/// Read-only path rules: dot-paths except `.git` / `.worktrees`, and no
/// symbolic link followed out of the project or the allowed paths.
void main() {
  group('validateRelativePath with allowDotPaths', () {
    test('.github/workflows/ci.yml is accepted with the option', () {
      expect(
        validateRelativePath('.github/workflows/ci.yml', allowDotPaths: true),
        isNull,
      );
    });

    test('.github/workflows/ci.yml is refused without the option', () {
      expect(validateRelativePath('.github/workflows/ci.yml'), isNotNull);
    });

    test('.env and nested dot-files are accepted with the option', () {
      expect(validateRelativePath('.env', allowDotPaths: true), isNull);
      expect(validateRelativePath('app/.fvmrc', allowDotPaths: true), isNull);
    });

    for (final path in [
      '.git/config',
      '.git',
      'sub/.git/HEAD',
      '.worktrees/x/file',
      'a/.worktrees',
    ]) {
      test('$path is refused with and without the option', () {
        expect(validateRelativePath(path, allowDotPaths: true), isNotNull);
        expect(validateRelativePath(path), isNotNull);
      });
    }

    test('parent traversal is still refused with the option', () {
      expect(validateRelativePath('../x', allowDotPaths: true), isNotNull);
      expect(validateRelativePath('a/../../x', allowDotPaths: true), isNotNull);
    });

    test('absolute paths are still refused with the option', () {
      expect(validateRelativePath('/etc/hosts', allowDotPaths: true), isNotNull);
    });

    test('a name that only starts with .git is accepted', () {
      expect(validateRelativePath('.gitignore', allowDotPaths: true), isNull);
      expect(validateRelativePath('.github/x', allowDotPaths: true), isNull);
    });
  });

  group('isHiddenPath with allowDotPaths', () {
    test('only .git and .worktrees segments are hidden', () {
      expect(isHiddenPath('.github/ci.yml', allowDotPaths: true), isFalse);
      expect(isHiddenPath('.env', allowDotPaths: true), isFalse);
      expect(isHiddenPath('.git/config', allowDotPaths: true), isTrue);
      expect(isHiddenPath('a/.worktrees/b', allowDotPaths: true), isTrue);
    });

    test('default is unchanged', () {
      expect(isHiddenPath('.github/ci.yml'), isTrue);
    });
  });

  group('resolveToolPath readOnly', () {
    late Directory project;

    setUp(() {
      project = Directory.systemTemp.createTempSync('ro_resolve_');
    });

    tearDown(() => project.deleteSync(recursive: true));

    test('accepts a dot-path', () {
      final r = resolveToolPath(
        projectDir: project.path,
        relPath: '.github/workflows/ci.yml',
        access: WorktreeAccess.read,
        readOnly: true,
      );
      expect(r.error, isNull);
      expect(r.absolutePath, endsWith('.github/workflows/ci.yml'));
    });

    test('refuses .worktrees instead of addressing a worktree', () {
      final r = resolveToolPath(
        projectDir: project.path,
        relPath: '.worktrees/x/file',
        access: WorktreeAccess.read,
        readOnly: true,
      );
      expect(r.error, contains('.worktrees'));
      expect(r.isWorktreePath, isFalse);
    });

    test('refuses .git', () {
      final r = resolveToolPath(
        projectDir: project.path,
        relPath: '.git/config',
        access: WorktreeAccess.read,
        readOnly: true,
      );
      expect(r.error, isNotNull);
    });
  });

  group('symbolic links', () {
    late Directory base;
    late String project;
    late String outside;

    setUp(() {
      base = Directory.systemTemp.createTempSync('ro_links_');
      project = p.join(base.path, 'project');
      outside = p.join(base.path, 'outside');
      Directory(p.join(project, 'lib')).createSync(recursive: true);
      Directory(p.join(project, '.git')).createSync();
      Directory(outside).createSync();
      File(p.join(project, 'lib', 'a.dart')).writeAsStringSync('a');
      File(p.join(project, '.git', 'config')).writeAsStringSync('c');
      File(p.join(outside, 'secret.txt')).writeAsStringSync('s');
      Link(p.join(project, 'out_file')).createSync(
        p.join(outside, 'secret.txt'),
      );
      Link(p.join(project, 'out_dir')).createSync(outside);
      Link(p.join(project, 'in_file')).createSync(
        p.join(project, 'lib', 'a.dart'),
      );
      Link(p.join(project, 'in_rel')).createSync('lib/a.dart');
      Link(p.join(project, 'to_git')).createSync(
        p.join(project, '.git', 'config'),
      );
      Link(p.join(project, 'broken')).createSync(p.join(base.path, 'nope'));
    });

    tearDown(() => base.deleteSync(recursive: true));

    String? check(String rel, {List<String>? allowed}) =>
        readOnlyRealPathError(
          p.join(project, rel),
          projectDir: project,
          allowedPaths: allowed ?? [project],
          shownPath: rel,
        );

    test('a plain file inside is accepted', () {
      expect(check('lib/a.dart'), isNull);
    });

    test('a link to a file outside the project is refused', () {
      expect(check('out_file'), contains(linksNotFollowedReason));
    });

    test('a link to a folder outside is refused, for listing and below', () {
      expect(check('out_dir'), contains(linksNotFollowedReason));
      expect(check('out_dir/secret.txt'), contains(linksNotFollowedReason));
    });

    test('a missing file below a link to outside is refused', () {
      expect(check('out_dir/missing.txt'), contains(linksNotFollowedReason));
    });

    test('a link to a file inside is accepted (absolute and relative)', () {
      expect(check('in_file'), isNull);
      expect(check('in_rel'), isNull);
    });

    test('a link into .git is refused', () {
      expect(check('to_git'), contains('not readable'));
    });

    test('a broken link is refused', () {
      expect(check('broken'), contains('could not be resolved'));
    });

    test('a missing plain file inside is accepted (reported later)', () {
      expect(check('lib/missing.dart'), isNull);
    });

    test('a path outside the allowed paths is refused', () {
      final allowed = [p.join(project, 'lib')];
      expect(check('lib/a.dart', allowed: allowed), isNull);
      expect(check('in_file', allowed: allowed), isNull);
      expect(check('out_file', allowed: allowed), isNotNull);
    });

    test('realPathInside resolves links on both sides', () {
      expect(realPathInside(p.join(project, 'in_file'), [project]), isTrue);
      expect(realPathInside(p.join(project, 'out_file'), [project]), isFalse);
      expect(realPathInside(p.join(project, 'broken'), [project]), isFalse);
      // A root reached through a link still matches its real contents.
      final rootLink = p.join(base.path, 'project_link');
      Link(rootLink).createSync(project);
      expect(realPathInside(p.join(project, 'lib/a.dart'), [rootLink]), isTrue);
    });
  });
}
