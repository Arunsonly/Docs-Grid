import 'dart:io';
import 'dart:convert';

import 'package:path/path.dart' as p;

/// Coalesce first-launch checks, including a successful empty result.
/// Permission and I/O failures can be retried but never become an empty result.
class FirstLaunchStorageProbe {
  Future<Map<String, String>?>? _result;
  bool _failed = false;

  Future<Map<String, String>?> run(
    Future<Map<String, String>?> Function() inspect, {
    bool retryFailed = false,
  }) {
    if (retryFailed && _failed) {
      _result = null;
      _failed = false;
    }
    return _result ??= Future<Map<String, String>?>.sync(inspect).then(
      (value) => value,
      onError: (Object error, StackTrace stack) {
        _failed = true;
        Error.throwWithStackTrace(error, stack);
      },
    );
  }
}

/// Inspects only known DocsGrid-managed shared-storage roots.
/// It never creates directories, changes the active root, or reads PDF bytes.
/// The result is a candidate, NOT a verification of snapshot/ZIP integrity.
class OldDocsGridSourceDiscovery {
  OldDocsGridSourceDiscovery._();

  static Future<Map<String, String>?> findIn(
    Iterable<Directory> possibleRoots, {
    DateTime? currentInstallAtUtc,
    bool strict = false,
  }) async {
    for (final root in possibleRoots) {
      final result = await inspect(root,
          currentInstallAtUtc: currentInstallAtUtc, strict: strict);
      if (result != null) return result;
    }
    return null;
  }

  static Future<Map<String, String>?> inspect(Directory root, {
    DateTime? currentInstallAtUtc,
    bool strict = false,
  }) async {
    if (!await root.exists()) { return null; }
    final canonical = Directory(p.join(root.path, 'My Files'));
    final system = Directory(p.join(root.path, 'System'));
    // A prior installation may have only a backup or only PDF folders.
    // Inspect canonical and legacy layouts independently; an empty new
    // hierarchy must never hide an existing legacy library in the same root.
    if (await canonical.exists() || await system.exists()) {
      final found = await _inspectLayout(root, true, currentInstallAtUtc, strict);
      if (found != null) return found;
    }
    return _inspectLayout(root, false, currentInstallAtUtc, strict);
  }

  static Future<Map<String, String>?> _inspectLayout(
      Directory root, bool newLayout, DateTime? currentInstallAtUtc,
      bool strict) async {
    final library = Directory(newLayout
        ? p.join(root.path, 'My Files', 'Folders')
        : p.join(root.path, 'Folders'));
    final documents = Directory(newLayout
        ? p.join(root.path, 'My Files', 'Unfiled')
        : p.join(root.path, 'Documents'));
    final database = Directory(newLayout
        ? p.join(root.path, 'System', 'Database')
        : p.join(root.path, 'Database'));
    final recovery = Directory(newLayout
        ? p.join(root.path, 'System', 'Recovery')
        : p.join(root.path, 'Recovery'));
    final backups = Directory(newLayout
        ? p.join(root.path, 'System', 'Backups')
        : p.join(root.path, 'Backups'));

    final hasMetadata = await _hasCompletedSnapshot(database, currentInstallAtUtc, strict: strict);
    final hasArchive = await _hasArchivedBackup(backups, currentInstallAtUtc, strict: strict);
    final hasPdfs = await _containsPdf(documents, currentInstallAtUtc, strict: strict) ||
        await _containsPdf(library, currentInstallAtUtc, strict: strict);
    if (!hasMetadata && !hasArchive && !hasPdfs) { return null; }

    return <String, String>{
      'rootUri': root.uri.toString(),
      'databaseUri': database.uri.toString(),
      'recoveryUri': recovery.uri.toString(),
      'libraryUri': library.uri.toString(),
      'documentsUri': documents.uri.toString(),
      'backupsUri': backups.uri.toString(),
      'fullBackupsUri': Directory(p.join(backups.path, 'Full')).uri.toString(),
      'databaseBackupsUri':
          Directory(p.join(backups.path, 'Database')).uri.toString(),
      'detectedSnapshot': '$hasMetadata',
      'detectedBackup': '$hasArchive',
      'detectedPdfs': '$hasPdfs',
    };
  }

  static bool _predatesInstall(DateTime modified, DateTime? installedAt) =>
      installedAt == null || modified.toUtc().isBefore(
          installedAt.toUtc());

  static Future<bool> _hasCompletedSnapshot(
      Directory database, DateTime? installedAt, {required bool strict}) async {
    if (!await database.exists()) { return false; }
    try {
      await for (final entry in database.list(followLinks: false)) {
        if (entry is! Directory ||
            !p.basename(entry.path).startsWith('snapshot_')) { continue; }
        final manifest = File(p.join(entry.path, 'manifest.json'));
        if (!await manifest.exists()) { continue; }
        try {
          if (await manifest.length() > 128 * 1024) { continue; }
          final contents = jsonDecode(await manifest.readAsString());
          if (contents is! Map ||
              contents['format'] != 'DocsGridPortableData' ||
              contents['formatVersion'] != 1) { continue; }
          final tables = contents['tables'];
          if (tables is! Map) { continue; }
          if (installedAt != null) {
            final createdAt = DateTime.tryParse(
                contents['createdAtUtc'] as String? ?? '');
            if (createdAt == null || !_predatesInstall(createdAt, installedAt)) {
              continue;
            }
          }
          // Empty installation snapshots with only default categories are
          // not proof that a previous user library is available to restore.
          if (['documents', 'folders', 'tags', 'reminders', 'history',
                'smart_collections'].any((key) =>
                  tables[key] is int && (tables[key] as int) > 0)) {
            return true;
          }
        } on FileSystemException {
          if (strict) rethrow;
        } catch (_) {
          // A malformed snapshot cannot trigger a false old-data prompt.
        }
      }
    } on FileSystemException {
      if (strict) rethrow;
      return false;
    }
    return false;
  }

  static Future<bool> _hasArchivedBackup(
      Directory backupRoot, DateTime? installedAt, {required bool strict}) async {
    if (!await backupRoot.exists()) { return false; }
    final candidates = <Directory>[
      backupRoot,
      Directory(p.join(backupRoot.path, 'Full')),
      Directory(p.join(backupRoot.path, 'Database')),
    ];
    for (final folder in candidates) {
      if (!await folder.exists()) { continue; }
      try {
        await for (final entry in folder.list(followLinks: false)) {
          if (entry is File && p.extension(entry.path).toLowerCase() == '.zip' &&
              _predatesInstall(await entry.lastModified(), installedAt)) {
            return true;
          }
          if (entry is Directory &&
              RegExp(r'^A[0-9]{3,}$').hasMatch(p.basename(entry.path))) {
            final base = File(p.join(entry.path,
                '${p.basename(entry.path)}.zip'));
            if (await base.exists() &&
                _predatesInstall(await base.lastModified(), installedAt)) {
              return true;
            }
          }
        }
      } on FileSystemException {
        if (strict) rethrow;
        continue;
      }
    }
    return false;
  }

  static Future<bool> _containsPdf(
      Directory directory, DateTime? installedAt, {required bool strict}) async {
    if (!await directory.exists()) { return false; }
    // Iterative, streamed traversal: no fixed entry count or folder depth.
    // Only known managed roots reach this function; never follow symlinks,
    // hidden folders, or read PDF bytes. Stop at the first qualifying PDF.
    final pending = <Directory>[directory];
    var processed = 0;
    while (pending.isNotEmpty) {
      final current = pending.removeLast();
      try {
        await for (final entity in current.list(followLinks: false)) {
          // Yield periodically even for a very large, empty library.
          if (++processed % 256 == 0) {
            await Future<void>.delayed(Duration.zero);
          }
          if (entity is File &&
              p.extension(entity.path).toLowerCase() == '.pdf' &&
              _predatesInstall(await entity.lastModified(), installedAt)) {
            return true;
          }
          if (entity is Directory && !p.basename(entity.path).startsWith('.')) {
            pending.add(entity);
          }
        }
      } on FileSystemException {
        // Preserve fail-closed first-launch behavior: an unreadable tree
        // is not evidence that a previous installation has no data.
        if (strict) rethrow;
      }
    }
    return false;
  }
}
