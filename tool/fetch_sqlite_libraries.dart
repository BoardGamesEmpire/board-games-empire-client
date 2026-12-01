// Fetches the prebuilt SQLite libraries CI's jobs need, where the sqlite3
// package's build hook reuses them.
//
// The hook downloads its library from a GitHub release whenever it isn't
// in place already. It doesn't look at the HTTP status and doesn't try
// again, so an error page from GitHub fails the job with "Hash of
// downloaded file ... is ...". A CI run started more than a dozen of those
// downloads, one per job that tests or builds against SQLite, and any of
// them could turn the run red.
//
// So CI's `generate` job runs this once. It tries each download again when
// it fails, and checks it against the digest the sqlite3 package publishes.
// The files travel to the other jobs with the generated sources. The hook
// checks the digest itself before it reuses a file, so a wrong one is
// replaced, never used.
//
// Usage:
//   dart run tool/fetch_sqlite_libraries.dart
//
// Run from the workspace, after `flutter pub get`.

import 'dart:io';

import 'src/release_download.dart';
import 'src/sqlite_libraries.dart';
import 'src/workspace_root.dart';

Future<void> main(List<String> args) async {
  if (args.isNotEmpty) {
    stderr
      ..writeln('Unknown argument(s): ${args.join(', ')}')
      ..writeln('Usage: dart run tool/fetch_sqlite_libraries.dart');
    exit(64); // EX_USAGE
  }

  try {
    for (final library in sqliteLibraries(workspaceRoot(), ciSqliteLibraries)) {
      final name = library.url.pathSegments.last;
      if (library.isCurrent) {
        stdout.writeln('$name: up to date');
        continue;
      }
      stdout.writeln('$name: fetching');
      library.file.parent.createSync(recursive: true);
      await downloadRelease(
        library.url,
        library.file,
        sha256Hex: library.sha256Hex,
      );
    }
  } on WorkspaceRootNotFound catch (e) {
    stderr.writeln(e.message);
    exit(1);
  } on SqliteLibrariesException catch (e) {
    stderr.writeln(e.message);
    exit(1);
  } on ReleaseDownloadException catch (e) {
    stderr.writeln(e.message);
    exit(1);
  }
}
