// Where fetch_sqlite_libraries puts the files the sqlite3 build hook reuses.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../src/sqlite_libraries.dart';
import 'fixture_workspace.dart';

void main() {
  late Directory tmp;
  final digest = sha256.convert(utf8.encode('linux')).toString();

  /// Writes a root whose package config names a sqlite3 package with
  /// [hashes] as its `asset_hashes.dart`. The path has a space, as a pub
  /// cache may.
  void writeRoot(String hashes) {
    final package = Directory('${tmp.path}/pub cache/sqlite3')
      ..createSync(recursive: true);
    File('${package.path}/lib/src/hook/asset_hashes.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync(hashes);
    File('${tmp.path}/.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'sqlite3',
              'rootUri': package.absolute.uri.toString(),
              'packageUri': 'lib/',
            },
          ],
        }),
      );
  }

  setUp(() => tmp = Directory.systemTemp.createTempSync('sqlite_libraries_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('reads the URL and digest, and places the file for the hook', () {
    writeRoot('''
const String? releaseTag = 'sqlite3-9.9.9';

const Map<String, String> assetNameToSha256Hash = {
  'libsqlite3mc.x64.linux.so': '$digest',
};
''');

    final library = sqliteLibraries(tmp, ['libsqlite3mc.x64.linux.so']).single;

    expect(
      library.url.toString(),
      'https://github.com/simolus3/sqlite3.dart/releases/download/'
      'sqlite3-9.9.9/libsqlite3mc.x64.linux.so',
    );
    expect(library.sha256Hex, digest);
    expect(
      library.file.path,
      '${tmp.path}/.dart_tool/hooks_runner/shared/sqlite3/build/'
      'download-${digest.substring(0, 8)}/libsqlite3mc.so',
    );
    expect(library.isCurrent, isFalse);

    library.file
      ..createSync(recursive: true)
      ..writeAsStringSync('linux');
    expect(library.isCurrent, isTrue);

    library.file.writeAsStringSync('<html>');
    expect(library.isCurrent, isFalse);
  });

  test('refuses a file the release does not list', () {
    writeRoot('''
const String? releaseTag = 'sqlite3-9.9.9';
const Map<String, String> assetNameToSha256Hash = {};
''');

    expect(
      () => sqliteLibraries(tmp, ['libsqlite3mc.x64.linux.so']),
      throwsA(
        isA<SqliteLibrariesException>().having(
          (e) => e.message,
          'message',
          contains('libsqlite3mc.x64.linux.so'),
        ),
      ),
    );
  });

  test('refuses a root that has not been resolved', () {
    expect(
      () => sqliteLibraries(tmp, ['libsqlite3mc.x64.linux.so']),
      throwsA(
        isA<SqliteLibrariesException>().having(
          (e) => e.message,
          'message',
          contains('flutter pub get'),
        ),
      ),
    );
  });

  // The layout belongs to the sqlite3 package, so a bump can change it
  // without a word. The files would then sit unused, and every job would
  // go back to its own unretried download.
  test('the resolved sqlite3 package still has the layout this reads', () {
    final libraries = sqliteLibraries(repoRoot, ciSqliteLibraries);
    expect(libraries, hasLength(ciSqliteLibraries.length));

    final package = sqlitePackageRoot(repoRoot);
    final assets = File(
      '${package.path}/lib/src/hook/assets.dart',
    ).readAsStringSync();
    final description = File(
      '${package.path}/lib/src/hook/compile/description.dart',
    ).readAsStringSync();

    expect(
      assets,
      contains(r"'download-${contentSha256Hash.substring(0, 8)}'"),
    );
    expect(description, contains('outputDirectoryShared.resolve(library'));
    expect(
      description,
      contains(
        'https://github.com/simolus3/sqlite3.dart/releases/download/'
        r'$RELEASE_TAG/$FILENAME',
      ),
    );
  });
}
