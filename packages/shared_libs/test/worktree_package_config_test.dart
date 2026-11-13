import 'dart:io';

import 'package:jhsware_code_shared_libs/shared_libs.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('worktreeCheckoutRoot', () {
    const root = '/dev/repo/.worktrees/fix-1';

    test('path inside a worktree returns the checkout root', () {
      expect(worktreeCheckoutRoot('$root/packages/a'), equals(root));
    });

    test('the checkout root returns itself', () {
      expect(worktreeCheckoutRoot(root), equals(root));
    });

    test('nested worktrees return the innermost checkout root', () {
      expect(
        worktreeCheckoutRoot('$root/.worktrees/fix-2/lib'),
        equals('$root/.worktrees/fix-2'),
      );
    });

    test('repository-side path returns null', () {
      expect(worktreeCheckoutRoot('/dev/repo/packages/a'), isNull);
    });

    test('.worktrees without a slug returns null', () {
      expect(worktreeCheckoutRoot('/dev/repo/.worktrees'), isNull);
    });

    test('slug-less inner .worktrees falls back to the outer checkout', () {
      expect(worktreeCheckoutRoot('$root/.worktrees'), equals(root));
    });

    test('matching is segment-exact', () {
      expect(worktreeCheckoutRoot('/dev/repo/.worktrees-backup/x'), isNull);
    });
  });

  group('missingWorktreePackageConfig', () {
    late Directory tmp;
    late String repo;
    late String worktree;

    void touch(String path) => File(path).createSync(recursive: true);

    void addPackageConfig(String dir) =>
        touch(p.join(dir, '.dart_tool', 'package_config.json'));

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('worktree_package_config_');
      repo = p.join(tmp.path, 'repo');
      worktree = p.join(repo, '.worktrees', 'fix-1');
      // The main checkout always has a pubspec and a package config: this is
      // the config Dart would wrongly fall back to.
      touch(p.join(repo, 'pubspec.yaml'));
      addPackageConfig(repo);
      Directory(worktree).createSync(recursive: true);
    });

    tearDown(() => tmp.deleteSync(recursive: true));

    test('repository-side project is never reported', () {
      expect(missingWorktreePackageConfig(Directory(repo)), isNull);
    });

    test('fresh worktree is reported even though the main checkout has a '
        'package config', () {
      touch(p.join(worktree, 'pubspec.yaml'));

      final message = missingWorktreePackageConfig(Directory(worktree));

      expect(message, contains('pub-get'));
      expect(message, contains(worktree));
    });

    test('worktree with its own package config is not reported', () {
      touch(p.join(worktree, 'pubspec.yaml'));
      addPackageConfig(worktree);

      expect(missingWorktreePackageConfig(Directory(worktree)), isNull);
    });

    test('workspace member is covered by the config at the checkout root', () {
      final member = p.join(worktree, 'packages', 'a');
      touch(p.join(worktree, 'pubspec.yaml'));
      touch(p.join(member, 'pubspec.yaml'));

      expect(
        missingWorktreePackageConfig(Directory(member)),
        contains('pub-get'),
      );

      addPackageConfig(worktree);

      expect(missingWorktreePackageConfig(Directory(member)), isNull);
    });

    test('sub-folder project with its own package config is not reported', () {
      final project = p.join(worktree, 'my_app');
      touch(p.join(project, 'pubspec.yaml'));

      expect(
        missingWorktreePackageConfig(Directory(project)),
        contains('pub-get'),
      );

      addPackageConfig(project);

      expect(missingWorktreePackageConfig(Directory(project)), isNull);
    });

    test('worktree directory without any pubspec is left alone', () {
      final scripts = p.join(worktree, 'scripts');
      Directory(scripts).createSync();

      expect(missingWorktreePackageConfig(Directory(scripts)), isNull);
    });

    test('nested worktree is judged against the innermost checkout', () {
      final inner = p.join(worktree, '.worktrees', 'fix-2');
      touch(p.join(worktree, 'pubspec.yaml'));
      addPackageConfig(worktree);
      touch(p.join(inner, 'pubspec.yaml'));

      final message = missingWorktreePackageConfig(Directory(inner));

      expect(message, contains(inner));
    });
  });
}
