import 'dart:io';

import 'package:drift/drift.dart';

/// Deletes a database [file] and its SQLite companions (`-wal`, `-shm`,
/// `-journal`), for the installers that replace a database that won't open:
/// `StorageScopeInstaller`'s key-loss recovery (#38, #428) and
/// `GameImageCacheScopeInstaller` (#449).
///
/// Best-effort and fully async: a file that is missing or momentarily locked
/// is skipped rather than pre-checked, which would take a blocking stat. If
/// the database file itself stays, the caller's reopen fails on it.
Future<void> deleteDatabaseFiles(File file) async {
  for (final path in [
    file.path,
    '${file.path}-wal',
    '${file.path}-shm',
    '${file.path}-journal',
  ]) {
    try {
      await File(path).delete();
    } on FileSystemException {
      // Absent, or momentarily locked.
    }
  }
}

/// Closes [db], ignoring any error: drift can throw again from `close()`
/// when the open failed, and the caller already has the error that matters.
Future<void> closeQuietly(GeneratedDatabase db) async {
  try {
    await db.close();
  } on Object catch (_) {
    // The executor never opened, or closing failed; either way it is done.
  }
}
