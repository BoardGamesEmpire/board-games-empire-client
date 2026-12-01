// Which commits release_commit.sh says only move the version. A wrong
// `true` lets CI skip the tests of a commit that changed something.
@TestOn('!windows')
library;

import 'dart:io';

import 'package:test/test.dart';

import 'fixture_workspace.dart';

void main() {
  late Directory tmp;
  late String repo;

  ProcessResult run(String executable, List<String> args) {
    final result = Process.runSync(
      executable,
      args,
      workingDirectory: repo,
      environment: Map.of(Platform.environment)
        ..removeWhere((name, _) => name.startsWith('GIT_')),
      includeParentEnvironment: false,
    );
    if (result.exitCode != 0) {
      fail('$executable ${args.join(' ')} failed:\n${result.stderr}');
    }
    return result;
  }

  void git(List<String> args) => run('git', [
    '-c',
    'commit.gpgsign=false',
    '-c',
    'core.hooksPath=/dev/null',
    '-c',
    'user.name=t',
    '-c',
    'user.email=t@example.invalid',
    ...args,
  ]);

  void write(String path, String text) => (File(
    '$repo/$path',
  )..createSync(recursive: true)).writeAsStringSync(text);

  void commit() {
    git(['add', '-A']);
    git(['commit', '-q', '-m', 'chore(release): 1.1.0']);
  }

  const pubspecs = [
    'pubspec.yaml',
    'apps/mobile/pubspec.yaml',
    'apps/desktop/pubspec.yaml',
    'apps/browser/pubspec.yaml',
  ];

  void writePubspecs(String version, {String extra = ''}) {
    for (final path in pubspecs) {
      write(path, 'name: x\nversion: $version\nenvironment:\n$extra');
    }
  }

  String answer() =>
      '${run('${repoRoot.path}/tool/release_commit.sh', ['HEAD']).stdout}'
          .trim();

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('release_commit_');
    repo = tmp.resolveSymbolicLinksSync();
    git(['init', '-q', '-b', 'main']);
    writePubspecs('1.0.0+1');
    write('lib/a.dart', 'a\n');
    write('packages/p/pubspec.yaml', 'name: p\nversion: 1.0.0+1\n');
    commit();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test('true when only the version lines move', () {
    writePubspecs('1.1.0+1');
    commit();

    expect(answer(), 'true');
  });

  test('false when a source file changes too', () {
    writePubspecs('1.1.0+1');
    write('lib/a.dart', 'b\n');
    commit();

    expect(answer(), 'false');
  });

  test('false when a pubspec changes more than its version', () {
    writePubspecs('1.1.0+1', extra: '  sdk: ^3.0.0\n');
    commit();

    expect(answer(), 'false');
  });

  // In a diff this removed line reads `--- note`, like a file header.
  test('false when a removed line looks like a diff header', () {
    writePubspecs('1.0.0+1', extra: '-- note\n');
    commit();
    writePubspecs('1.1.0+1');
    commit();

    expect(answer(), 'false');
  });

  test('false when the version is not a plain X.Y.Z+N', () {
    writePubspecs('1.1.0-beta.1+1');
    commit();

    expect(answer(), 'false');
  });

  test("false when another package's version moves", () {
    write('packages/p/pubspec.yaml', 'name: p\nversion: 1.1.0+1\n');
    commit();

    expect(answer(), 'false');
  });

  test('false when a file is added, deleted or renamed', () {
    write('apps/tv/pubspec.yaml', 'name: tv\nversion: 1.1.0+1\n');
    commit();
    expect(answer(), 'false');

    git(['rm', '-q', 'apps/tv/pubspec.yaml']);
    git(['commit', '-q', '-m', 'x']);
    expect(answer(), 'false');

    git(['mv', 'apps/mobile/pubspec.yaml', 'apps/pubspec.yaml']);
    git(['commit', '-q', '-m', 'x']);
    expect(answer(), 'false');
  });

  test('false when a file only changes mode', () {
    run('chmod', ['+x', 'pubspec.yaml']);
    commit();

    expect(answer(), 'false');
  });

  test('false for an empty commit', () {
    git(['commit', '-q', '--allow-empty', '-m', 'x']);

    expect(answer(), 'false');
  });

  test('false for a merge commit', () {
    git(['checkout', '-q', '-b', 'side']);
    writePubspecs('1.1.0+1');
    commit();
    git(['checkout', '-q', 'main']);
    git(['merge', '-q', '--no-ff', '-m', 'merge', 'side']);

    expect(answer(), 'false');
  });

  test('false for a commit with no parent', () {
    git(['checkout', '-q', '--orphan', 'fresh']);
    git(['commit', '-q', '-m', 'x']);

    expect(answer(), 'false');
  });
}
