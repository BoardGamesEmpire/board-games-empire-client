import 'dart:convert';
import 'dart:io';

import 'release_download.dart';

/// The release files CI's jobs need: Linux for `flutter test`, and the
/// three ABIs of the universal APK.
const ciSqliteLibraries = <String>[
  'libsqlite3mc.x64.linux.so',
  'libsqlite3mc.arm.android.so',
  'libsqlite3mc.arm64.android.so',
  'libsqlite3mc.x64.android.so',
];

const _baseUrl = 'https://github.com/simolus3/sqlite3.dart/releases/download';

/// Where the sqlite3 build hook looks for a library before downloading it,
/// relative to the workspace root.
const _sharedDirectory = '.dart_tool/hooks_runner/shared/sqlite3/build';

/// One prebuilt library of the resolved sqlite3 package's release.
final class SqliteLibrary {
  /// The library at [url], which belongs at [file].
  SqliteLibrary({
    required this.url,
    required this.sha256Hex,
    required this.file,
  });

  /// The release download.
  final Uri url;

  /// The digest the sqlite3 package publishes for it, as lowercase hex.
  final String sha256Hex;

  /// Where the build hook looks for it.
  final File file;

  /// Whether [file] is there and matches [sha256Hex], the same test the
  /// hook applies before it reuses one.
  bool get isCurrent => file.existsSync() && sha256Of(file) == sha256Hex;
}

/// The libraries called [names] in the release of the sqlite3 package that
/// [root] resolved.
///
/// The release and the digests come from that package, so a bump needs no
/// change here. The hook puts a file in a directory named after its digest,
/// and drops the architecture and system from its name.
List<SqliteLibrary> sqliteLibraries(Directory root, List<String> names) {
  final package = sqlitePackageRoot(root);
  final hashes = File('${package.path}/lib/src/hook/asset_hashes.dart');
  if (!hashes.existsSync()) {
    throw SqliteLibrariesException(
      'The resolved sqlite3 package has no ${hashes.path}. Its build hook '
      'changed, so tool/src/sqlite_libraries.dart needs to follow.',
    );
  }
  final source = hashes.readAsStringSync();
  final tag = RegExp("releaseTag = '([^']+)'").firstMatch(source)?.group(1);
  if (tag == null) {
    throw SqliteLibrariesException('${hashes.path} names no release.');
  }
  return [
    for (final name in names)
      _library(root, name, tag, _digest(source, name, hashes.path)),
  ];
}

/// The directory of the sqlite3 package [root] resolved.
Directory sqlitePackageRoot(Directory root) {
  final config = File('${root.path}/.dart_tool/package_config.json');
  if (!config.existsSync()) {
    throw SqliteLibrariesException(
      'No ${config.path}. Run `flutter pub get` first.',
    );
  }
  final json = jsonDecode(config.readAsStringSync()) as Map<String, dynamic>;
  for (final package
      in (json['packages'] as List).cast<Map<String, dynamic>>()) {
    if (package['name'] == 'sqlite3') {
      return Directory.fromUri(
        config.absolute.uri.resolve(package['rootUri'] as String),
      );
    }
  }
  throw SqliteLibrariesException('The workspace does not resolve sqlite3.');
}

String _digest(String source, String name, String path) {
  final match = RegExp(
    "'${RegExp.escape(name)}':\\s*'([0-9a-f]{64})'",
  ).firstMatch(source);
  if (match == null) {
    throw SqliteLibrariesException('$path has no SHA-256 for $name.');
  }
  return match.group(1)!;
}

SqliteLibrary _library(
  Directory root,
  String name,
  String tag,
  String digest,
) {
  final fileName = '${name.split('.').first}.${name.split('.').last}';
  return SqliteLibrary(
    url: Uri.parse('$_baseUrl/$tag/$name'),
    sha256Hex: digest,
    file: File(
      '${root.path}/$_sharedDirectory/download-${digest.substring(0, 8)}/'
      '$fileName',
    ),
  );
}

/// The resolved sqlite3 package couldn't be read.
final class SqliteLibrariesException implements Exception {
  /// Carries [message] for the person who ran the script.
  SqliteLibrariesException(this.message);

  /// What to tell the person who ran the script.
  final String message;

  @override
  String toString() => message;
}
