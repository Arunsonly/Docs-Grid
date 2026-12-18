import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_move_service.dart';
import 'package:docs_grid/features/folders/data/folder_repository.dart';
import 'package:docs_grid/features/documents/data/document_profile_repository.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/documents/data/home_dashboard_cache.dart';
import 'package:docs_grid/features/documents/data/phone_recent_history.dart';
import 'package:docs_grid/features/documents/data/phone_trash_origin.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:docs_grid/features/tools/document_tools_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _pdf = '%PDF-1.7\\nDocsGrid restore integration fixture';
final _pdfBytes = Uint8List.fromList(utf8.encode(_pdf));
final _pdfHash = sha256.convert(_pdfBytes).toString();

Map<String, List<Map<String, Object?>>> _backupRows({
  bool withReminder = false,
  bool withFolder = false,
  bool withCollection = false,
}) => {
  'folders': withFolder ? [{
    'id': 'folder-1', 'name': 'Insurance', 'parent_id': null,
    'storage_uri_or_relative_path': null,
    'created_at': '2026-01-01T00:00:00Z',
    'updated_at': '2026-01-01T00:00:00Z', 'deleted_at': null,
  }] : <Map<String, Object?>>[],
  'documents': [{
    'id': 'document-1', 'name': 'Policy', 'original_name': 'Policy.pdf',
    'storage_uri': 'backup-pdf://document-1', 'relative_path': null,
    'mime_type': 'application/pdf', 'size_bytes': _pdfBytes.length,
    'sha256': _pdfHash, 'folder_id': withFolder ? 'folder-1' : null, 'category_id': null,
    'extracted_text_status': 'pending', 'expiry_date': null,
    'created_at': '2026-01-01T00:00:00Z', 'updated_at': '2026-01-01T00:00:00Z',
    'last_opened_at': null, 'deleted_at': null, 'source': null, 'metadata_json': null,
  }],
  'categories': <Map<String, Object?>>[],
  'tags': <Map<String, Object?>>[],
  'document_tags': <Map<String, Object?>>[],
  'reminders': withReminder ? [{
    'id': 'reminder-1', 'document_id': 'document-1', 'title': 'Renew policy',
    'note': null, 'remind_at_utc': '2035-01-01T09:00:00Z', 'timezone_id': 'UTC',
    'recurrence_rule': null, 'recurrence_end_at': null, 'lead_days': null,
    'enabled': 0, 'status': 'scheduled', 'snoozed_until': null,
    'next_fire_at_utc': '2035-01-01T09:00:00Z', 'notification_id': null,
    'created_at': '2026-01-01T00:00:00Z', 'updated_at': '2026-01-01T00:00:00Z',
    'completed_at': null,
  }] : <Map<String, Object?>>[],
  'history': <Map<String, Object?>>[],
  'settings': <Map<String, Object?>>[],
  'document_text_index': <Map<String, Object?>>[],
  'smart_collections': withCollection ? [{
    'id': 'collection-1', 'name': 'Recent policies', 'query_text': 'policy',
    'favorites_only': 0, 'recent_only': 1,
    'created_at': '2026-01-01T00:00:00Z',
    'updated_at': '2026-01-01T00:00:00Z',
  }] : <Map<String, Object?>>[],
};

Future<File> _makeBackup(Directory directory, {bool withReminder = false, bool withFolder = false, bool withCollection = false, bool deletedFolder = false, int documentCount = 1, bool identicalPayloads = false,
  void Function(Map<String, List<Map<String, Object?>>>)? configureRows}) async {
  final archive = Archive();
  final rows = _backupRows(withReminder: withReminder, withFolder: withFolder, withCollection: withCollection);
  if (deletedFolder) {
    rows['folders']!.single['deleted_at'] = '2026-02-01T00:00:00Z';
    rows['documents']!.single['deleted_at'] = '2026-02-01T00:00:00Z';
  }
  final documentTemplate = Map<String, Object?>.from(rows['documents']!.single);
  final payloads = <String, Uint8List>{};
  rows['documents'] = List.generate(documentCount, (index) {
    final id = index == 0 ? 'document-1' : 'large-document-$index';
    final bytes = (index == 0 || identicalPayloads) ? _pdfBytes : Uint8List.fromList(utf8.encode('%PDF-1.7 document $index'));
    payloads[id] = bytes;
    return {...documentTemplate, 'id': id, 'sha256': sha256.convert(bytes).toString(),
      'size_bytes': bytes.length};
  });
  configureRows?.call(rows);
  final metadataFiles = <Map<String, Object?>>[];
  for (final entry in rows.entries) {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(entry.value)));
    final name = '${entry.key}.json';
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
    metadataFiles.add({
      'entry': name,
      'sizeBytes': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
    });
  }
  for (final entry in payloads.entries) {
    archive.addFile(ArchiveFile('pdfs/${entry.key}.pdf', entry.value.length, entry.value));
  }
  final manifest = {
    'format': 'DocsGridBackup', 'version': 1, 'backupType': 'full',
    'backupId': 'restore-test', 'databaseSchemaVersion': 9,
    'createdAt': '2026-01-01T00:00:00Z',
    'tables': {for (final entry in rows.entries) entry.key: entry.value.length},
    'metadataFiles': metadataFiles,
    'files': [for (final entry in payloads.entries) {
      'documentId': entry.key, 'entry': 'pdfs/${entry.key}.pdf',
      'sha256': sha256.convert(entry.value).toString(), 'originalName': 'Policy.pdf',
    }],
  };
  final manifestBytes = Uint8List.fromList(utf8.encode(jsonEncode(manifest)));
  archive.addFile(ArchiveFile('manifest.json', manifestBytes.length, manifestBytes));
  final encoded = ZipEncoder().encode(archive);
  final file = File('${directory.path}/restore_fixture.zip');
  await file.writeAsBytes(encoded, flush: true);
  return file;
}

Future<Database> _openV7Database(Directory directory) async {
  final path = '${directory.path}/restore.db';
  final v1 = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 1,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onCreate: (db, _) async {
        await db.execute('''CREATE TABLE folders (
          id TEXT PRIMARY KEY, name TEXT NOT NULL, parent_id TEXT,
          storage_uri_or_relative_path TEXT, created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL, deleted_at TEXT,
          FOREIGN KEY(parent_id) REFERENCES folders(id) ON DELETE RESTRICT)''');
        await db.execute('''CREATE TABLE documents (
          id TEXT PRIMARY KEY, name TEXT NOT NULL, original_name TEXT,
          storage_uri TEXT, relative_path TEXT,
          mime_type TEXT NOT NULL DEFAULT 'application/pdf',
          size_bytes INTEGER NOT NULL DEFAULT 0, sha256 TEXT, folder_id TEXT,
          category_id TEXT, extracted_text_status TEXT NOT NULL DEFAULT 'pending',
          expiry_date TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
          last_opened_at TEXT, deleted_at TEXT, source TEXT, metadata_json TEXT,
          FOREIGN KEY(folder_id) REFERENCES folders(id) ON DELETE RESTRICT)''');
        await db.execute('''CREATE TABLE reminders (
          id TEXT PRIMARY KEY, document_id TEXT, title TEXT NOT NULL, note TEXT,
          remind_at_utc TEXT NOT NULL, timezone_id TEXT NOT NULL,
          recurrence_rule TEXT, recurrence_end_at TEXT, lead_days INTEGER,
          enabled INTEGER NOT NULL DEFAULT 1, status TEXT NOT NULL DEFAULT 'scheduled',
          snoozed_until TEXT, next_fire_at_utc TEXT NOT NULL, notification_id INTEGER,
          created_at TEXT NOT NULL, updated_at TEXT NOT NULL, completed_at TEXT,
          FOREIGN KEY(document_id) REFERENCES documents(id) ON DELETE SET NULL)''');
        await db.execute('CREATE TABLE schema_migrations (version INTEGER PRIMARY KEY, applied_at TEXT NOT NULL)');
        await db.execute('CREATE INDEX idx_folders_parent ON folders(parent_id, deleted_at)');
        await db.execute('CREATE INDEX idx_documents_folder ON documents(folder_id, deleted_at)');
        await db.execute('CREATE INDEX idx_reminders_next_fire ON reminders(status, enabled, next_fire_at_utc)');
        await db.execute('CREATE INDEX idx_reminders_document ON reminders(document_id)');
      },
    ),
  );
  await v1.close();
  return databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: AppDatabase.schemaVersion,
      onConfigure: (db) async => db.execute('PRAGMA foreign_keys = ON'),
      onUpgrade: (db, oldVersion, newVersion) =>
          AppDatabase.forTesting(() async => db).upgradeForTesting(
            db, oldVersion, newVersion,
          ),
    ),
  );
}

Future<File> _makeExistingPdf(Directory directory) async {
  final file = File('${directory.path}/existing_policy.pdf');
  // Use different bytes from the archive fixture so this scenario tests an
  // ID collision, not the separate same-content deduplication path.
  final existingBytes = Uint8List.fromList(
    utf8.encode('%PDF-1.7\\nExisting local policy fixture'),
  );
  await file.writeAsBytes(existingBytes, flush: true);
  return file;
}

Future<void> _insertExistingDocument(
  Database db, {
  String id = 'document-1',
  required File pdfFile,
}) async {
  await db.insert('documents', {
    'id': id, 'name': 'Existing policy', 'mime_type': 'application/pdf',
    'storage_uri': pdfFile.path, 'relative_path': null,
    'size_bytes': await pdfFile.length(),
    'sha256': (await sha256.bind(pdfFile.openRead()).first).toString(),
    'created_at': '2025-01-01T00:00:00Z', 'updated_at': '2025-01-01T00:00:00Z',
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory temp;
  late Directory appDocuments;
  late Directory appSupport;
  late Database db;
  late DocumentToolsService service;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('docsgrid_restore_integration_');
    appDocuments = Directory('${temp.path}/app_documents');
    appSupport = Directory('${temp.path}/app_support');
    await appDocuments.create(recursive: true);
    await appSupport.create(recursive: true);
    messenger.setMockMethodCallHandler(pathChannel, (call) async {
      if (call.method == 'getApplicationDocumentsDirectory') return appDocuments.path;
      if (call.method == 'getApplicationSupportDirectory') return appSupport.path;
      if (call.method == 'getTemporaryDirectory') return temp.path;
      throw MissingPluginException('Unexpected path_provider method: ${call.method}');
    });
    db = await _openV7Database(temp);
    service = DocumentToolsService(database: AppDatabase.forTesting(() async => db));
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(pathChannel, null);
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'), null);
    await db.close();
    if (await temp.exists()) await temp.delete(recursive: true);
  });



  group('Targeted MOVE audit 20261214', () {
    test('Phone to Grid assigns a new import modification time', () async {
      final source = await _makeExistingPdf(temp);
      final stamp = DateTime.utc(2024, 4, 3, 12, 34);
      await source.setLastModified(stamp);
      SharedPreferences.setMockInitialValues({});
      messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'), (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        switch (call.method) {
          case 'copyPdfToPath':
            await source.copy(args['destinationPath'] as String);
            return true;
          case 'sha256Pdf':
            return (await sha256.bind(source.openRead()).first).toString();
          case 'deletePdf':
            expect(args['expectedSha256'], (await sha256.bind(source.openRead()).first).toString());
            await source.delete();
            return true;
          default:
            throw MissingPluginException('Unexpected storage call: ${call.method}');
        }
      });
      final repo = DocumentRepository(database: AppDatabase.forTesting(() async => db));
      final result = await repo.moveExternalPdfToGrid(
        sourceUri: 'content://media/external_primary/file/201',
        displayName: 'Policy.pdf',
      );
      expect(result.added, 1);
      expect(await source.exists(), isFalse);
      final destination = File((await repo.recentActivity()).single.storagePath);
      final modified = (await destination.lastModified()).toUtc();
      expect(modified.isAfter(stamp), isTrue);
      expect(DateTime.now().toUtc().difference(modified).inSeconds.abs(), lessThan(60),
        reason: 'Phone to Grid creates a new Grid import at the time of Move');
    });

    test('Grid to Grid preserves original physical modified time and ID', () async {
      final source = await _makeExistingPdf(temp);
      final stamp = DateTime.utc(2024, 4, 3, 12, 34);
      await source.setLastModified(stamp);
      await _insertExistingDocument(db, pdfFile: source);
      await db.insert('folders', {
        'id': 'target', 'name': 'Target', 'sort_order': 0,
        'created_at': '2026-01-01T00:00:00Z', 'updated_at': '2026-01-01T00:00:00Z',
      });
      final repo = DocumentRepository(database: AppDatabase.forTesting(() async => db));
      final before = (await repo.list()).single;
      await repo.moveToFolder(before, 'target');
      final after = (await repo.list()).single;
      expect(after.id, before.id);
      expect(after.createdAt, before.createdAt);
      expect(after.updatedAt, before.updatedAt, reason: 'Grid display date is unchanged');
      expect(after.folderId, 'target');
      expect(await source.exists(), isFalse);
      final destination = File(after.storagePath);
      expect(await destination.exists(), isTrue);
      expect((await destination.lastModified()).toUtc(), stamp);
    });

    test('Grid move retains bytes referenced through a file URI', () async {
      final source = await _makeExistingPdf(temp);
      await _insertExistingDocument(db, pdfFile: source);
      final repo = DocumentRepository(database: AppDatabase.forTesting(() async => db));
      final before = (await repo.list()).single;
      await _insertExistingDocument(db, id: 'shared', pdfFile: source);
      await db.update('documents', {'storage_uri': source.uri.toString()},
          where: 'id = ?', whereArgs: ['shared']);
      await db.insert('folders', {
        'id': 'target', 'name': 'Target', 'sort_order': 0,
        'created_at': '2026-01-01T00:00:00Z', 'updated_at': '2026-01-01T00:00:00Z',
      });
      await repo.moveToFolder(before, 'target');
      expect(await source.exists(), isTrue);
      final moved = await repo.getById(before.id);
      expect(moved!.folderId, 'target');
      expect(await File(moved.storagePath).readAsBytes(), await source.readAsBytes());
    });

    test('a stale selection rolls back the whole trash operation', () async {
      final source = await _makeExistingPdf(temp);
      await _insertExistingDocument(db, pdfFile: source);
      await _insertExistingDocument(db, id: 'second', pdfFile: await source.copy('${temp.path}/second.pdf'));
      final repo = DocumentRepository(database: AppDatabase.forTesting(() async => db));
      final selection = await repo.list();
      expect(selection, hasLength(2));
      await db.update('documents', {'storage_uri': 'changed.pdf'},
          where: 'id = ?', whereArgs: [selection.last.id]);
      await expectLater(repo.moveManyToTrash(selection), throwsStateError);
      expect(await db.query('documents', where: 'deleted_at IS NOT NULL'), isEmpty);
      await expectLater(repo.moveToTrash(selection.last), throwsStateError);
      expect(await db.query('documents', where: 'deleted_at IS NOT NULL'), isEmpty);
      expect(await source.exists(), isTrue);
    });

    test('Same Grid folder is reported as no move in a batch', () async {
      final source = await _makeExistingPdf(temp);
      await _insertExistingDocument(db, pdfFile: source);
      final repo = DocumentRepository(database: AppDatabase.forTesting(() async => db));
      final before = (await repo.list()).single;
      final result = await repo.moveManyToFolder([before], before.folderId);
      expect(await source.exists(), isTrue);
      expect((await repo.list()).single.storagePath, before.storagePath);
      expect(result['moved'], 0, reason: 'No physical or logical relocation occurred');
    });

    test('Grid folder reparent records actual logical and physical locations', () async {
      final oldDir = await Directory('${temp.path}/Insurance').create();
      final newParent = await Directory('${temp.path}/Motor').create();
      final source = File('${oldDir.path}/Policy.pdf');
      await source.writeAsBytes(_pdfBytes);
      for (final row in [('insurance', 'Insurance', oldDir.path), ('motor', 'Motor', newParent.path)]) {
        await db.insert('folders', {
          'id': row.$1, 'name': row.$2, 'storage_uri_or_relative_path': row.$3,
          'sort_order': 0, 'created_at': '2026-01-01T00:00:00Z',
          'updated_at': '2026-01-01T00:00:00Z',
        });
      }
      await _insertExistingDocument(db, pdfFile: source);
      await db.update('documents', {'folder_id': 'insurance'});
      final repo = FolderRepository(database: AppDatabase.forTesting(() async => db));
      await repo.moveManyToParent(['insurance'], 'motor');
      final row = (await db.query('folders', where: 'id = ?', whereArgs: ['insurance'])).single;
      expect(row['parent_id'], 'motor');
      expect(row['storage_uri_or_relative_path'], oldDir.path,
        reason: 'Characterization: logical reparent retains physical path');
      expect(await source.exists(), isTrue);
      expect(await File('${newParent.path}/Insurance/Policy.pdf').exists(), isFalse);
      expect((await db.query('documents')).single['storage_uri'], source.path);
    });

    test('Grid to Phone records whether Grid membership is retained', () async {
      final source = await _makeExistingPdf(temp);
      await _insertExistingDocument(db, pdfFile: source);
      final destinationDir = await Directory('${temp.path}/PhoneTarget').create();
      messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'), (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        switch (call.method) {
          case 'copyPdf':
            final copy = await File.fromUri(Uri.parse(args['sourceUri'] as String))
              .copy('${destinationDir.path}/${args['name']}');
            return copy.uri.toString();
          case 'sha256Pdf':
            return (await sha256.bind(File.fromUri(Uri.parse(args['uri'] as String)).openRead()).first).toString();
          default:
            throw MissingPluginException('Unexpected storage call: ${call.method}');
        }
      });
      final repo = DocumentRepository(database: AppDatabase.forTesting(() async => db));
      final before = (await repo.list()).single;
      await repo.moveToFolder(before, null, destinationUri: destinationDir.uri.toString());
      final after = (await repo.list()).single;
      expect(after.id, before.id, reason: 'Characterization: Grid membership is retained');
      expect(after.folderId, isNull);
      expect(File.fromUri(Uri.parse(after.storagePath)).parent.path, destinationDir.path);
      expect(await source.exists(), isFalse);
    });

    test('Phone to Grid does not delete a source changed after staging', () async {
      final source = await _makeExistingPdf(temp);
      final changed = utf8.encode('%PDF-1.7 externally modified after staging');
      SharedPreferences.setMockInitialValues({});
      messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'), (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        switch (call.method) {
          case 'copyPdfToPath':
            await source.copy(args['destinationPath'] as String);
            await source.writeAsBytes(changed, flush: true);
            return true;
          case 'deletePdf':
            await source.delete();
            return true;
          case 'sha256Pdf':
            return (await sha256.bind(source.openRead()).first).toString();
          default:
            throw MissingPluginException('Unexpected storage call: ${call.method}');
        }
      });
      final repo = DocumentRepository(database: AppDatabase.forTesting(() async => db));
      try {
        await repo.moveExternalPdfToGrid(
          sourceUri: 'content://media/external_primary/file/202',
          displayName: 'Policy.pdf',
        );
      } on StateError {
        // A safe refusal is acceptable; the edited source must survive.
      }
      expect(await source.exists(), isTrue,
        reason: 'Unarchived external edits must not be destroyed by Move');
      expect(await source.readAsBytes(), orderedEquals(changed));
    });

    test('SAF fallback reports the actual suffixed destination filename', () async {
      final source = await _makeExistingPdf(temp);
      const destination = 'content://com.android.externalstorage.documents/tree/ABCD-1234%3A/document/ABCD-1234%3APolicy%20(1).pdf';
      final copied = File('${temp.path}/Policy (1).pdf');
      messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'), (call) async {
        final args = Map<String, dynamic>.from(call.arguments as Map);
        switch (call.method) {
          case 'copyPdf':
            await source.copy(copied.path);
            return destination;
          case 'sha256Pdf':
            final file = args['uri'] == destination ? copied : source;
            return (await sha256.bind(file.openRead()).first).toString();
          case 'samePhysicalPdf':
            return false;
          case 'pdfMoveMetadata':
            return {'name': 'Policy (1).pdf', 'sizeBytes': await copied.length(),
              'lastModified': (await copied.lastModified()).millisecondsSinceEpoch};
          case 'deletePdf':
            await source.delete();
            return true;
          default:
            throw MissingPluginException('Unexpected storage call: ${call.method}');
        }
      });
      final result = await const PhonePdfMoveService().moveEntry(
        sourceUri: 'content://media/external_primary/file/203',
        displayName: 'Policy.pdf',
        destinationFolderUri: 'content://com.android.externalstorage.documents/tree/ABCD-1234%3A',
      );
      expect(await copied.exists(), isTrue);
      expect(await source.exists(), isFalse);
      expect(result['name'], 'Policy (1).pdf',
        reason: 'Recent and Starred must receive the actual destination name');
      expect(result['sizeBytes'], await copied.length());
      expect(result['lastModified'], (await copied.lastModified()).millisecondsSinceEpoch);
    });
  });

  test('database retention preserves full and unknown ZIPs in a mixed folder', () async {
    final first = await service.createBackup(includePdfs: false);
    final directory = first.parent;
    final full = await (await _makeBackup(temp)).copy('${directory.path}/DocsGrid_full.zip');
    final unknown = File('${directory.path}/DocsGrid_unknown.zip');
    await unknown.writeAsString('unrelated');
    for (final file in [full, unknown]) {
      await file.setLastModified(DateTime.utc(2020));
    }
    for (var i = 0; i < 14; i++) {
      await first.copy('${directory.path}/DocsGrid_db_$i.zip');
    }
    await service.createBackup(includePdfs: false);
    expect(await full.exists(), isTrue);
    expect(await unknown.readAsString(), 'unrelated');
    expect(await directory.list().where((file) => file.path.endsWith('.zip')).length, 16);
  });

  test('interrupted restore removes only its pending copy and preserves complete PDFs', () async {
    final original = await _makeExistingPdf(temp);
    await _insertExistingDocument(db, pdfFile: original);
    final originalHash = (await sha256.bind(original.openRead()).first).toString();
    final resolved = await temp.resolveSymbolicLinks();
    final destination = File('$resolved/12345678-1234-1234-1234-123456789abc_Policy.pdf');
    await destination.writeAsBytes(_pdfBytes, flush: true);
    final pending = File('${destination.path}.pending');
    await pending.writeAsString('interrupted payload', flush: true);
    final other = File('$resolved/unrelated.pending');
    await other.writeAsString('not owned by restore', flush: true);
    final operations = Directory('${appSupport.path}/docsgrid/recovery/operations');
    final active = await Directory('${operations.path}/active').create(recursive: true);
    final journal = File('${active.path}/interrupted.jsonl');
    await journal.writeAsString('${jsonEncode({
      'format': 'DocsGridRestoreOperation', 'version': 1,
      'status': 'copying', 'destination': destination.path,
      'pending': pending.path, 'sha256': _pdfHash, 'documentId': 'restore-test',
    })}\n', flush: true);
    await service.recoverInterruptedRestore();
    expect(await pending.exists(), isFalse);
    expect(await destination.readAsBytes(), _pdfBytes);
    expect(await other.exists(), isTrue);
    expect((await sha256.bind(original.openRead()).first).toString(), originalHash);
    expect(await db.query('documents'), hasLength(1));
    expect(await journal.exists(), isFalse);
    expect(await File('${operations.path}/interrupted.jsonl').exists(), isTrue);
    await service.recoverInterruptedRestore();
    expect(await destination.exists(), isTrue);
  });

  test('archive discovery deduplicates known paths and ignores unrelated files', () async {
    final root = Directory('${temp.path}/old/Backups');
    final full = await Directory('${root.path}/Full').create(recursive: true);
    final database = await Directory('${root.path}/Database').create();
    final series = await Directory('${full.path}/A001').create();
    final sources = <File>[
      File('${root.path}/DocsGrid_legacy.zip'),
      File('${full.path}/DocsGrid_full.zip'),
      File('${database.path}/DocsGrid_database.zip'),
      File('${series.path}/A001.zip'),
    ];
    for (var i = 0; i < sources.length; i++) {
      await sources[i].writeAsString('archive candidate $i');
      await sources[i].setLastModified(DateTime.utc(2026, 11, 20 + i));
    }
    await File('${root.path}/unrelated.zip').writeAsString('keep');
    await File('${full.path}/DocsGrid_ignore.txt').writeAsString('keep');
    final found = await service.listPortableBackupArchives(sourceLocations: {
      'backupsUri': root.uri.toString(),
      'fullBackupsUri': full.uri.toString(),
      'databaseBackupsUri': database.uri.toString(),
      'legacyRootUri': root.parent.uri.toString(),
    });
    expect(found.map((file) => file.path).toList(),
        sources.reversed.map((file) => file.path).toList());
    for (var i = 0; i < sources.length; i++) {
      expect(await sources[i].readAsString(), 'archive candidate $i');
    }
    expect(await File('${root.path}/unrelated.zip').readAsString(), 'keep');
  });

  test('newest restore skips damaged Full archive and cancellation preserves all originals', () async {
    final original = await _makeExistingPdf(temp);
    await _insertExistingDocument(db, pdfFile: original);
    final before = await original.readAsBytes();
    final beforeRows = await db.query('documents');
    final full = await Directory('${temp.path}/old/Backups/Full').create(recursive: true);
    final database = await Directory('${temp.path}/old/Backups/Database').create();
    final good = await (await _makeBackup(temp)).copy('${full.path}/DocsGrid_good.zip');
    final damaged = File('${full.path}/DocsGrid_damaged.zip');
    final newerDatabase = File('${database.path}/DocsGrid_newer.zip');
    await damaged.writeAsString('not a ZIP');
    await newerDatabase.writeAsString('not a ZIP either');
    await good.setLastModified(DateTime.utc(2026, 11, 20));
    await damaged.setLastModified(DateTime.utc(2026, 11, 21));
    await newerDatabase.setLastModified(DateTime.utc(2026, 11, 22));
    final goodHash = (await sha256.bind(good.openRead()).first).toString();
    var confirmations = 0;
    final restored = await service.restoreNewestPortableBackup(
      sourceLocations: {
        'fullBackupsUri': full.uri.toString(),
        'databaseBackupsUri': database.uri.toString(),
      },
      confirm: (count) async {
        confirmations++;
        expect(count, 1);
        return false;
      },
    );
    expect(restored, isNull);
    expect(confirmations, 1);
    expect(await original.readAsBytes(), before);
    expect(await db.query('documents'), beforeRows);
    expect((await sha256.bind(good.openRead()).first).toString(), goodHash);
    expect(await damaged.readAsString(), 'not a ZIP');
    expect(await newerDatabase.readAsString(), 'not a ZIP either');
  });

  test('missing portable archives fail without changing existing library', () async {
    final original = await _makeExistingPdf(temp);
    await _insertExistingDocument(db, pdfFile: original);
    final before = await db.query('documents');
    await expectLater(service.restoreNewestPortableBackup(sourceLocations: {
      'fullBackupsUri': Directory('${temp.path}/missing').uri.toString(),
    }), throwsStateError);
    expect(await db.query('documents'), before);
    expect(await original.exists(), isTrue);
  });

  test('full backup publishes only a verified ZIP and leaves earlier backup intact', () async {
    SharedPreferences.setMockInitialValues({});
    final original = await _makeExistingPdf(temp);
    await _insertExistingDocument(db, pdfFile: original);
    final first = await service.createStandaloneFullBackup();
    final digest = (await sha256.bind(first.openRead()).first).toString();
    await expectLater(service.createStandaloneFullBackup(onStage: (stage) {
      if (stage == 'Verifying ZIP and checksums…') throw StateError('simulated interruption');
    }), throwsStateError);
    final files = await first.parent.list().where((entry) => entry is File).toList();
    expect(files.map((entry) => entry.path), [first.path]);
    expect((await sha256.bind(first.openRead()).first).toString(), digest);
    expect(await service.validateBackup(first), 1);
  });

  test('migration never deletes a canonical PDF when raw path and file URI differ', () async {
    final root = Directory('${temp.path}/canonical');
    await root.create(recursive: true);
    final pdf = File('${root.path}/Existing policy.pdf');
    await pdf.writeAsBytes(_pdfBytes, flush: true);
    // The database has a raw /storage-style path; the platform returns file://.
    await _insertExistingDocument(db, pdfFile: pdf);
    var unexpectedCopies = 0;
    var deletionCalls = 0;
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'),
        (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      switch (call.method) {
        case 'findChildUri':
          expect(args['name'], 'Existing policy.pdf');
          return pdf.uri.toString();
        case 'sha256Pdf':
          expect(args['uri'], pdf.uri.toString());
          return _pdfHash;
        case 'copyPdf':
          unexpectedCopies++;
          throw StateError('Already-present PDF must not be copied again.');
        case 'deletePdf':
          deletionCalls++;
          throw StateError('Original PDF must not be deleted by migration.');
        default:
          throw MissingPluginException('Unexpected storage call: ${call.method}');
      }
    });
    final repository = DocumentRepository(
        database: AppDatabase.forTesting(() async => db));
    final count = await repository.migrateExistingLibraryToSelectedStorage(
        destinationRootUriOverride: root.uri.toString());
    expect(count, 1);
    expect(unexpectedCopies, 0);
    expect(deletionCalls, 0);
    expect(await pdf.exists(), isTrue,
        reason: 'A different URI spelling must not delete the physical PDF.');
    expect(await pdf.readAsBytes(), orderedEquals(_pdfBytes));
    final updated = (await db.query('documents')).single;
    expect(updated['storage_uri'], pdf.uri.toString());
  });

  test('migration copies and verifies a PDF without removing the legacy source', () async {
    final sourceRoot = Directory('${temp.path}/old_storage');
    final targetRoot = Directory('${temp.path}/new_storage');
    await sourceRoot.create(recursive: true);
    await targetRoot.create(recursive: true);
    final original = File('${sourceRoot.path}/Existing policy.pdf');
    final target = File('${targetRoot.path}/Existing policy.pdf');
    await original.writeAsBytes(_pdfBytes, flush: true);
    await _insertExistingDocument(db, pdfFile: original);
    var copied = 0;
    var deletionCalls = 0;
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'),
        (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      switch (call.method) {
        case 'findChildUri':
          if (await target.exists()) return target.uri.toString();
          throw PlatformException(code: 'NOT_FOUND');
        case 'copyPdf':
          expect(args['parentUri'], targetRoot.uri.toString());
          await original.copy(target.path);
          copied++;
          return target.uri.toString();
        case 'sha256Pdf':
          return (await sha256.bind(
            File.fromUri(Uri.parse(args['uri'] as String)).openRead(),
          ).first).toString();
        case 'deletePdf':
          deletionCalls++;
          throw StateError('Neither original nor verified target should be deleted.');
        default:
          throw MissingPluginException('Unexpected storage call: ${call.method}');
      }
    });
    final repository = DocumentRepository(
        database: AppDatabase.forTesting(() async => db));
    final count = await repository.migrateExistingLibraryToSelectedStorage(
        destinationRootUriOverride: targetRoot.uri.toString());
    expect(count, 1);
    expect(copied, 1);
    expect(deletionCalls, 0);
    expect(await original.readAsBytes(), orderedEquals(_pdfBytes));
    expect(await target.readAsBytes(), orderedEquals(_pdfBytes));
    expect((await db.query('documents')).single['storage_uri'],
        target.uri.toString());
    // Retry must be idempotent: neither source is deleted and no extra copy
    // is created when the existing destination has a matching SHA-256.
    expect(await repository.migrateExistingLibraryToSelectedStorage(
        destinationRootUriOverride: targetRoot.uri.toString()), 1);
    expect(copied, 1);
    expect(deletionCalls, 0);
    expect(await original.readAsBytes(), orderedEquals(_pdfBytes));
    expect(await target.readAsBytes(), orderedEquals(_pdfBytes));
  });

  test('Phone PDF move deletes source; verified Grid copy appears in Grid Recent', () async {
    const sourceUri = 'content://media/external_primary/file/1000702003';
    final source = File('${temp.path}/10th result.pdf');
    final contents = utf8.encode('%PDF-1.7 phone-to-grid test PDF');
    await source.writeAsBytes(contents, flush: true);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(PhoneRecentHistory.storageKey, [
      jsonEncode({'uri': sourceUri, 'name': '10th result.pdf',
        'openedAt': '2026-11-17T11:12:00Z'}),
      jsonEncode({'uri': 'content://media/external_primary/file/5',
        'name': 'Other.pdf'}),
    ]);
    var deleted = false;
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'),
        (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      switch (call.method) {
        case 'copyPdfToPath':
          expect(args['sourceUri'], sourceUri);
          await source.copy(args['destinationPath'] as String);
          return true;
        case 'sha256Pdf':
          return (await sha256.bind(source.openRead()).first).toString();
        case 'deletePdf':
          expect(args['uri'], sourceUri);
          deleted = true;
          await source.delete();
          return true;
        default:
          throw MissingPluginException('Unexpected storage call: ${call.method}');
      }
    });
    final repository = DocumentRepository(
        database: AppDatabase.forTesting(() async => db));
    final result = await repository.moveExternalPdfToGrid(
      sourceUri: sourceUri, displayName: '10th result.pdf',
    );
    expect(result.added, 1);
    expect(deleted, isTrue);
    expect(await source.exists(), isFalse);
    final recent = await repository.recentActivity();
    expect(recent, hasLength(1),
        reason: 'Newly added Grid PDFs are part of Grid Recent.');
    final gridFile = File(recent.single.storagePath);
    expect(await gridFile.exists(), isTrue);
    expect(await gridFile.readAsBytes(), orderedEquals(contents));
    expect(await PhoneRecentHistory.removeMovedSource(sourceUri), isTrue);
    final saved = prefs.getStringList(PhoneRecentHistory.storageKey)!;
    expect(saved, hasLength(1));
    expect(jsonDecode(saved.single)['uri'], 'content://media/external_primary/file/5');
  });

  test('Duplicate Phone move keeps Phone original and Phone Recent untouched', () async {
    const sourceUri = 'content://media/external_primary/file/120';
    final source = File('${temp.path}/duplicate_policy.pdf');
    await source.writeAsBytes(_pdfBytes);
    final originalGrid = File('${temp.path}/original_grid.pdf');
    await originalGrid.writeAsBytes(_pdfBytes);
    await _insertExistingDocument(db, id: 'already-in-grid', pdfFile: originalGrid);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final recentItem = jsonEncode({'uri': sourceUri, 'name': 'duplicate_policy.pdf'});
    await prefs.setStringList(PhoneRecentHistory.storageKey, [recentItem]);
    var deletes = 0;
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'),
        (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      switch (call.method) {
        case 'copyPdfToPath':
          await source.copy(args['destinationPath'] as String);
          return true;
        case 'sha256Pdf':
          return (await sha256.bind(source.openRead()).first).toString();
        case 'deletePdf':
          deletes++;
          return true;
        default:
          throw MissingPluginException('Unexpected storage call: ${call.method}');
      }
    });
    final repository = DocumentRepository(
        database: AppDatabase.forTesting(() async => db));
    final result = await repository.moveExternalPdfToGrid(
      sourceUri: sourceUri, displayName: 'duplicate_policy.pdf');
    expect(result.added, 0);
    expect(result.duplicates, 1);
    expect(deletes, 0);
    expect(await source.exists(), isTrue);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), [recentItem]);
    expect(await repository.recentActivity(), hasLength(1));
  });

  test('Phone source delete denial preserves Phone Recent and verified Grid copy', () async {
    const sourceUri = 'content://media/external_primary/file/121';
    final source = File('${temp.path}/delete_denied.pdf');
    final contents = utf8.encode('%PDF-1.7 deletion denied');
    await source.writeAsBytes(contents);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final recentItem = jsonEncode({'uri': sourceUri, 'name': 'delete_denied.pdf'});
    await prefs.setStringList(PhoneRecentHistory.storageKey, [recentItem]);
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'),
        (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      switch (call.method) {
        case 'copyPdfToPath':
          await source.copy(args['destinationPath'] as String);
          return true;
        case 'sha256Pdf':
          return (await sha256.bind(source.openRead()).first).toString();
        case 'deletePdf':
          return false; // Android did not authorize deletion of this provider.
        default:
          throw MissingPluginException('Unexpected storage call: ${call.method}');
      }
    });
    final repository = DocumentRepository(
        database: AppDatabase.forTesting(() async => db));
    await expectLater(
      repository.moveExternalPdfToGrid(
          sourceUri: sourceUri, displayName: 'delete_denied.pdf'),
      throwsStateError,
    );
    expect(await source.readAsBytes(), orderedEquals(contents));
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), [recentItem]);
    final grid = await repository.recentActivity();
    expect(grid, hasLength(1));
    expect(await File(grid.single.storagePath).readAsBytes(),
        orderedEquals(contents));
  });

  test('verified Insurance mapping survives five restores without extra PDF copies', () async {
    final original = Directory('${appDocuments.path}/Folders/Insurance');
    await original.create(recursive: true);
    final row = Map<String, Object?>.from(_backupRows(withFolder: true)['folders']!.single);
    row['storage_uri_or_relative_path'] = original.path;
    await db.insert('folders', row);
    final backup = await _makeBackup(temp, withFolder: true, withReminder: true);
    for (var i = 0; i < 5; i++) {
      expect(await service.restoreBackup(backup, confirm: (_) async => true), i == 0 ? 1 : 0);
    }
    final folders = await db.query('folders');
    expect(folders, hasLength(1));
    expect(folders.single['storage_uri_or_relative_path'], original.path);
    expect(await db.query('documents'), hasLength(1));
    expect(await db.query('reminders'), hasLength(1));
    final documents = await db.query('documents');
    expect(File(documents.single['storage_uri'] as String).parent.path, original.path);
    expect(await original.list().length, 1);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });


  test('old Restored Insurance is repaired; next PDF uses original folder', () async {
    final base = Directory('${appDocuments.path}/DocsGrid/Library/Folders');
    final original = Directory('${base.path}/Insurance');
    final legacy = Directory('${base.path}/Restored_1794904040961709/Insurance_360d1ef9');
    await original.create(recursive: true);
    await legacy.create(recursive: true);
    final oldBytes = utf8.encode('%PDF-1.7 independent legacy policy');
    final oldPdf = File('${legacy.path}/old.pdf');
    await oldPdf.writeAsBytes(oldBytes);
    await db.insert('folders', {
      ..._backupRows(withFolder: true)['folders']!.single,
      'storage_uri_or_relative_path': Uri.file(legacy.path).toString(),
    });
    await db.insert('documents', {
      'id': 'legacy-doc', 'name': 'Old policy', 'mime_type': 'application/pdf',
      'folder_id': 'folder-1', 'storage_uri': Uri.file(oldPdf.path).toString(),
      'sha256': sha256.convert(oldBytes).toString(), 'size_bytes': oldBytes.length,
      'created_at': '2025-01-01T00:00:00Z',
      'updated_at': '2025-01-01T00:00:00Z',
    });
    final zip = await _makeBackup(temp, withFolder: true);
    Map<String, int>? preview;
    expect(await service.restoreBackup(zip, confirm: (_) async => true,
        confirmPlan: (value) async {preview = value; return true;}), 1);
    expect(preview!['legacyFolderRepairs'], 1);
    expect(preview!['legacyPdfsToCopy'], 1);
    expect((await db.query('folders')).single['storage_uri_or_relative_path'],
        original.path);
    expect((await db.query('documents')).length, 2);
    for (final row in await db.query('documents')) {
      final uri = row['storage_uri'] as String;
      final path = uri.startsWith('file://') ? Uri.parse(uri).toFilePath() : uri;
      expect(File(path).parent.path, original.path);
      expect(await File(path).exists(), isTrue);
    }
    expect(await oldPdf.readAsBytes(), orderedEquals(oldBytes));
    expect(await service.restoreBackup(zip, confirm: (_) async => true,
        confirmPlan: (_) async => true), 0);
    expect(await original.list().length, 2);
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'), (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      if (call.method == 'copyPdf') {
        expect(args['parentUri'], original.path);
        final input = File.fromUri(Uri.parse(args['sourceUri'] as String));
        return (await input.copy('${original.path}/${args['name']}')).uri.toString();
      }
      if (call.method == 'sha256Pdf') {
        final input = File.fromUri(Uri.parse(args['uri'] as String));
        return (await sha256.bind(input.openRead()).first).toString();
      }
      throw MissingPluginException('Unexpected import channel operation');
    });
    final incoming = File('${temp.path}/new.pdf');
    await incoming.writeAsString('%PDF-1.7 brand new document');
    final summary = await DocumentRepository(
        database: AppDatabase.forTesting(() async => db))
        .importScannedPdf(incoming, targetFolderId: 'folder-1');
    expect(summary.added, 1);
    expect(await original.list().length, 3);
    expect(await oldPdf.exists(), isTrue);
  });

  test('declined legacy folder repair leaves original and old storage untouched', () async {
    final base = Directory('${appDocuments.path}/DocsGrid/Library/Folders');
    final original = Directory('${base.path}/Insurance');
    final legacy = Directory('${base.path}/Restored_1794904040961709/Insurance_360d1ef9');
    await original.create(recursive: true);
    await legacy.create(recursive: true);
    await db.insert('folders', {
      ..._backupRows(withFolder: true)['folders']!.single,
      'storage_uri_or_relative_path': legacy.path,
    });
    final old = File('${legacy.path}/old.pdf');
    await old.writeAsBytes(_pdfBytes);
    await db.insert('documents', {
      'id': 'old-doc', 'name': 'Old', 'mime_type': 'application/pdf',
      'folder_id': 'folder-1', 'storage_uri': old.path,
      'sha256': _pdfHash, 'size_bytes': _pdfBytes.length,
      'created_at': '2025-01-01T00:00:00Z',
      'updated_at': '2025-01-01T00:00:00Z',
    });
    final zip = await _makeBackup(temp, withFolder: true);
    Map<String, int>? preview;
    expect(await service.restoreBackup(zip, confirm: (_) async => true,
        confirmPlan: (value) async {preview = value; return false;}), isNull);
    expect(preview!['legacyFolderRepairs'], 1);
    expect((await db.query('folders')).single['storage_uri_or_relative_path'], legacy.path);
    expect(await old.readAsBytes(), orderedEquals(_pdfBytes));
    expect(await original.list().length, 0);
  });

  test('legacy SHA mismatch fails before changing any mapping', () async {
    final base = Directory('${appDocuments.path}/DocsGrid/Library/Folders');
    final original = Directory('${base.path}/Insurance');
    final legacy = Directory('${base.path}/Restored_1794904040961709/Insurance_360d1ef9');
    await original.create(recursive: true);
    await legacy.create(recursive: true);
    await db.insert('folders', {
      ..._backupRows(withFolder: true)['folders']!.single,
      'storage_uri_or_relative_path': legacy.path,
    });
    final old = File('${legacy.path}/old.pdf');
    await old.writeAsString('%PDF-1.7 wrong original contents');
    await db.insert('documents', {
      'id': 'old-doc', 'name': 'Old', 'mime_type': 'application/pdf',
      'folder_id': 'folder-1', 'storage_uri': old.path,
      'sha256': _pdfHash, 'size_bytes': _pdfBytes.length,
      'created_at': '2025-01-01T00:00:00Z',
      'updated_at': '2025-01-01T00:00:00Z',
    });
    final zip = await _makeBackup(temp, withFolder: true);
    await expectLater(service.restoreBackup(zip, confirm: (_) async => true,
        confirmPlan: (_) async => true), throwsA(isA<StateError>()));
    expect((await db.query('folders')).single['storage_uri_or_relative_path'], legacy.path);
    expect(await original.list().length, 0);
    expect(await old.readAsString(), '%PDF-1.7 wrong original contents');
  });

  test('physical Insurance without a database row is reused after hash verification', () async {
    final original = Directory('${appDocuments.path}/DocsGrid/Library/Folders/Insurance');
    await original.create(recursive: true);
    final pdf = File('${original.path}/original.pdf');
    await pdf.writeAsBytes(_pdfBytes);
    final backup = await _makeBackup(temp, withFolder: true);
    expect(await service.restoreBackup(backup, confirm: (_) async => true), 0);
    final folders = await db.query('folders');
    expect(folders.single['storage_uri_or_relative_path'], original.path);
    expect((await db.query('documents')).single['storage_uri'], pdf.path);
    expect(await original.list().length, 1);
  });

  test('independent records with identical PDF bytes keep distinct physical files', () async {
    final backup = await _makeBackup(temp, withFolder: true,
        documentCount: 2, identicalPayloads: true);
    expect(await service.restoreBackup(backup, confirm: (_) async => true), 2);
    final documents = await db.query('documents');
    expect(documents, hasLength(2));
    final physicalPaths = documents.map((row) => row['storage_uri'] as String).toSet();
    expect(physicalPaths, hasLength(2),
        reason: 'Move or delete of one document must never invalidate another.');
    for (final path in physicalPaths) {
      expect(await File(path).exists(), isTrue);
      expect((await sha256.bind(File(path).openRead()).first).toString(), _pdfHash);
    }
    expect(await service.restoreBackup(backup, confirm: (_) async => true), 0);
    expect(await db.query('documents'), hasLength(2));
  });

  test('existing same-hash document never shares its physical file with another record', () async {
    final existing = File('${temp.path}/existing_same_content.pdf');
    await existing.writeAsBytes(_pdfBytes);
    await _insertExistingDocument(db, id: 'other-document', pdfFile: existing);
    final backup = await _makeBackup(temp, withFolder: true);
    expect(await service.restoreBackup(backup, confirm: (_) async => true), 1);
    final all = await db.query('documents');
    expect(all, hasLength(2));
    final restored = all.singleWhere((row) => row['id'] == 'document-1');
    expect(restored['storage_uri'], isNot(existing.path));
    expect(await existing.readAsBytes(), orderedEquals(_pdfBytes));
  });

  test('same path with different identity fails without touching original', () async {
    await db.insert('folders', {
      ..._backupRows(withFolder: true)['folders']!.single,
      'id': 'unrelated', 'created_at': '2020-01-01T00:00:00Z',
    });
    final backup = await _makeBackup(temp, withFolder: true);
    await expectLater(service.restoreBackup(backup, confirm: (_) async => true),
        throwsA(isA<StateError>()));
    expect(await db.query('folders'), hasLength(1));
    expect(await db.query('documents'), isEmpty);
  });

  test('preview cancellation performs no library mutation', () async {
    final backup = await _makeBackup(temp, withFolder: true);
    Map<String, int>? preview;
    expect(await service.restoreBackup(backup, confirm: (_) async => true,
      confirmPlan: (plan) async { preview = plan; return false; }), isNull);
    expect(preview!['newPdfs'], 1);
    expect(preview!['newFolders'], 1);
    expect(await db.query('folders'), isEmpty);
    expect(await db.query('documents'), isEmpty);
    // No restore checkpoint or full ZIP backup is allowed before a plan is
    // accepted. A cancelled preview must not consume backup retention slots.
    final fullBackups = Directory('${appDocuments.path}/DocsGrid/Backups/Full');
    if (await fullBackups.exists()) {
      expect(await fullBackups.list().toList(), isEmpty);
    }
  });

  test('library write during preview invalidates plan', () async {
    final backup = await _makeBackup(temp, withFolder: true);
    await expectLater(service.restoreBackup(backup, confirm: (_) async => true,
      confirmPlan: (_) async {
        await db.insert('folders', {'id': 'concurrent', 'name': 'Other',
          'created_at': '2026-01-01', 'updated_at': '2026-01-01'});
        return true;
      }), throwsA(isA<StateError>()));
    expect((await db.query('folders')).single['id'], 'concurrent');
    expect(await db.query('documents'), isEmpty);
  });

  test('same filename different contents never overwrites original bytes', () async {
    final original = Directory('${appDocuments.path}/DocsGrid/Library/Folders/Insurance');
    await original.create(recursive: true);
    final pdf = File('${original.path}/Policy.pdf');
    await pdf.writeAsString('%PDF-1.7 original protected');
    final backup = await _makeBackup(temp, withFolder: true);
    expect(await service.restoreBackup(backup, confirm: (_) async => true), 1);
    expect(await pdf.readAsString(), '%PDF-1.7 original protected');
    expect(await original.list().length, 2);
  });

  Future<Directory> mockSnapshotStorage({bool corruptRead = false,
      Future<void> Function()? duringWrite}) async {
    final root = Directory('${temp.path}/snapshots');
    await root.create();
    var changed = false;
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'), (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      switch (call.method) {
        case 'createDirectory':
          final directory = Directory('${Uri.parse(args['parentUri'] as String).toFilePath()}/${args['name']}');
          await directory.create();
          return directory.uri.toString();
        case 'writeTextFile':
          final file = File('${Uri.parse(args['parentUri'] as String).toFilePath()}/${args['name']}');
          await file.writeAsString(args['contents'] as String);
          if (!changed && duringWrite != null) { changed = true; await duringWrite(); }
          return file.uri.toString();
        case 'readTextFile':
          final file = File.fromUri(Uri.parse(args['uri'] as String));
          if (corruptRead && file.path.endsWith('folders.json')) return 'corrupt';
          return file.readAsString();
        case 'listDirectory':
          final directory = Directory.fromUri(Uri.parse(args['uri'] as String));
          return [for (final file in await directory.list().toList()) {
            'uri': file.uri.toString(), 'name': file.uri.pathSegments.where((s) => s.isNotEmpty).last,
            'isDirectory': file is Directory,
          }];
      }
      throw MissingPluginException('Unexpected snapshot method: ${call.method}');
    });
    service = DocumentToolsService(database: AppDatabase.forTesting(() async => db),
      snapshotLocations: () async => {'databaseUri': root.uri.toString()});
    return root;
  }

  test('snapshot readback verified and unchanged revision creates no second directory', () async {
    final root = await mockSnapshotStorage();
    final first = await service.createPortableMetadataSnapshot();
    expect(await service.createPortableMetadataSnapshot(), first);
    expect(await root.list().length, 1);
    expect(await AppDatabase.forTesting(() async => db).isPortableSnapshotDirty(), isFalse);
  });

  test('missing published snapshot forces a fresh verified recovery point', () async {
    final root = await mockSnapshotStorage();
    final previous = await service.createPortableMetadataSnapshot();
    await Directory('${root.path}/$previous').delete(recursive: true);
    final replacement = await service.createPortableMetadataSnapshot();
    expect(replacement, isNot(previous));
    expect(await Directory('${root.path}/$replacement').exists(), isTrue);
    expect(await service.createPortableMetadataSnapshot(), replacement);
  });

  test('snapshot verification failure preserves dirty revision and older content', () async {
    final root = await mockSnapshotStorage(corruptRead: true);
    final unknown = File('${root.path}/user-notes.txt');
    await unknown.writeAsString('keep');
    await expectLater(service.createPortableMetadataSnapshot(), throwsA(isA<StateError>()));
    expect(await AppDatabase.forTesting(() async => db).isPortableSnapshotDirty(), isTrue);
    expect(await unknown.readAsString(), 'keep');
  });

  test('database write during snapshot stays dirty for subsequent capture', () async {
    await mockSnapshotStorage(duringWrite: () async {
      await db.insert('folders', {'id': 'concurrent', 'name': 'Later',
        'created_at': '2026-01-01', 'updated_at': '2026-01-01'});
    });
    await service.createPortableMetadataSnapshot();
    expect(await AppDatabase.forTesting(() async => db).isPortableSnapshotDirty(), isTrue);
    await service.createPortableMetadataSnapshot();
    expect(await AppDatabase.forTesting(() async => db).isPortableSnapshotDirty(), isFalse);
  });

  test('verified retention prunes only owned complete snapshots', () async {
    final root = await mockSnapshotStorage();
    final unknown = Directory('${root.path}/snapshot_unknown');
    await unknown.create();
    await File('${unknown.path}/keep.pdf').writeAsString('user content');
    for (var i = 0; i < 10; i++) {
      await db.insert('folders', {'id': 'folder-$i', 'name': 'Folder $i',
        'created_at': '2026-01-01', 'updated_at': '2026-01-01'});
      await service.createPortableMetadataSnapshot();
    }
    expect(await root.list().length, lessThanOrEqualTo(9));
    expect(await File('${unknown.path}/keep.pdf').readAsString(), 'user content');
    expect(DocumentToolsService.snapshotDiagnostics['removedSnapshots'], greaterThan(0));
  });

  test('deleted source folder retains deleted state without revival', () async {
    final backup = await _makeBackup(temp, withFolder: true, deletedFolder: true);
    expect(await service.restoreBackup(backup, confirm: (_) async => true), 1);
    expect((await db.query('folders')).single['deleted_at'], isNotNull);
    expect((await db.query('documents')).single['deleted_at'], isNotNull);
    expect(await service.restoreBackup(backup, confirm: (_) async => true), 0);
    expect(await db.query('folders'), hasLength(1));
    expect(await db.query('documents'), hasLength(1));
  });

  test('deleted backup folder never merges into same-name active folder', () async {
    await db.insert('folders', _backupRows(withFolder: true)['folders']!.single);
    final backup = await _makeBackup(temp, withFolder: true, deletedFolder: true);
    await expectLater(service.restoreBackup(backup, confirm: (_) async => true), throwsA(isA<StateError>()));
    expect((await db.query('folders')).single['deleted_at'], isNull);
    expect(await db.query('documents'), isEmpty);
  });


  test('Insurance Save stays physically readable after database close/reopen and one-day file age', () async {
    final insurance = Directory('${appDocuments.path}/DocsGrid/My Files/Folders/Insurance');
    await insurance.create(recursive: true);
    await db.insert('folders', {
      ..._backupRows(withFolder: true)['folders']!.single,
      'storage_uri_or_relative_path': insurance.uri.toString(),
    });
    final source = File('${temp.path}/today-insurance.pdf');
    final originalBytes = Uint8List.fromList(
      utf8.encode('%PDF-1.7\nInsurance persistent real bytes\n%%EOF'),
    );
    final originalSha = sha256.convert(originalBytes).toString();
    await source.writeAsBytes(originalBytes, flush: true);
    messenger.setMockMethodCallHandler(
        const MethodChannel('docsgrid/storage'), (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      if (call.method == 'copyPdf') {
        expect(args['parentUri'], insurance.uri.toString());
        final incoming = File.fromUri(Uri.parse(args['sourceUri'] as String));
        final saved = await incoming.copy('${insurance.path}/${args['name']}');
        return saved.uri.toString();
      }
      if (call.method == 'sha256Pdf') {
        final saved = File.fromUri(Uri.parse(args['uri'] as String));
        return (await sha256.bind(saved.openRead()).first).toString();
      }
      throw MissingPluginException('Unexpected Android storage call: ${call.method}');
    });

    final firstSession = DocumentRepository(
      database: AppDatabase.forTesting(() async => db));
    final result = await firstSession.importScannedPdf(
      source, displayName: 'Insurance policy', targetFolderId: 'folder-1');
    expect(result.added, 1);
    expect(result.failed, 0);
    final firstRows = await db.query('documents',
        where: 'name = ?', whereArgs: ['Insurance policy']);
    expect(firstRows, hasLength(1));
    final documentId = firstRows.single['id'] as String;
    final savedUri = firstRows.single['storage_uri'] as String;
    expect(StorageLocationService.gridPdfReferenceKind(savedUri),
        GridPdfReferenceKind.possibleFile);
    final saved = File.fromUri(Uri.parse(savedUri));
    expect(saved.parent.path, insurance.path);
    expect((await sha256.bind(saved.openRead()).first).toString(), originalSha);
    // Check a file aged overnight, then discard the SQLite connection to
    // reproduce opening a new repository session rather than reusing UI RAM.
    await saved.setLastModified(DateTime.now().subtract(const Duration(days: 1)));
    await db.close();
    db = await databaseFactoryFfi.openDatabase('${temp.path}/restore.db',
      options: OpenDatabaseOptions(
        version: AppDatabase.schemaVersion,
        onConfigure: (database) async =>
          database.execute('PRAGMA foreign_keys = ON'),
      ),
    );
    final reopened = DocumentRepository(
      database: AppDatabase.forTesting(() async => db));
    final record = await reopened.getById(documentId);
    expect(record, isNotNull);
    expect(record!.folderId, 'folder-1');
    expect(record.storagePath, savedUri);
    expect(await saved.exists(), isTrue);
    expect(await saved.readAsBytes(), originalBytes);
    expect((await sha256.bind(saved.openRead()).first).toString(), originalSha);
    expect((await db.query('folders', where: 'id = ?',
        whereArgs: ['folder-1'])).single['deleted_at'], isNull);
  });

  test('new PDF import after restore uses the verified original Insurance folder', () async {
    final original = Directory('${appDocuments.path}/Folders/Insurance');
    await original.create(recursive: true);
    await db.insert('folders', {..._backupRows(withFolder: true)['folders']!.single,
      'storage_uri_or_relative_path': original.path});
    final backup = await _makeBackup(temp, withFolder: true);
    await service.restoreBackup(backup, confirm: (_) async => true);
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'), (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      if (call.method == 'copyPdf') {
        expect(args['parentUri'], original.path);
        final source = File.fromUri(Uri.parse(args['sourceUri'] as String));
        return (await source.copy('${original.path}/${args['name']}')).uri.toString();
      }
      if (call.method == 'sha256Pdf') {
        final file = File.fromUri(Uri.parse(args['uri'] as String));
        return (await sha256.bind(file.openRead()).first).toString();
      }
      throw MissingPluginException('Unexpected import call: ${call.method}');
    });
    final incoming = File('${temp.path}/new.pdf');
    await incoming.writeAsString('%PDF-1.7 new imported policy');
    final repository = DocumentRepository(database: AppDatabase.forTesting(() async => db));
    expect((await repository.importScannedPdf(incoming, targetFolderId: 'folder-1')).added, 1);
    final rows = await db.query('documents', where: 'id != ?', whereArgs: ['document-1']);
    final imported = File.fromUri(Uri.parse(rows.single['storage_uri'] as String));
    expect(imported.parent.path, original.path);
    expect(await imported.readAsBytes(), await incoming.readAsBytes());
    expect(await original.list().length, 2);
  });

  test('incomplete snapshot cleanup requires ownership, grace and two valid points', () async {
    final root = await mockSnapshotStorage();
    Future<Directory> incomplete(String name, int hours, {bool owned = true}) async {
      final directory = Directory('${root.path}/$name');
      await directory.create();
      await File('${directory.path}/folders.json').writeAsString('[]');
      if (owned) {
        await File('${directory.path}/operation.json').writeAsString(jsonEncode({
        'format': 'DocsGridSnapshotOperation', 'version': 1, 'directoryName': name,
        'createdAtUtc': DateTime.now().toUtc().subtract(Duration(hours: hours)).toIso8601String(),
      }));
      }
      return directory;
    }
    final old = await incomplete('snapshot_interrupted_old', 72);
    final recent = await incomplete('snapshot_interrupted_recent', 1);
    final unknown = await incomplete('snapshot_legacy_unknown', 720, owned: false);
    await service.createPortableMetadataSnapshot();
    expect(await old.exists(), isTrue);
    await db.insert('folders', {'id': 'later', 'name': 'Later',
      'created_at': '2026-01-01', 'updated_at': '2026-01-01'});
    await service.createPortableMetadataSnapshot();
    expect(await old.exists(), isFalse);
    expect(await recent.exists(), isTrue);
    expect(await unknown.exists(), isTrue);
  });

  for (final count in [1000, 10000]) {
    test('streamed ZIP restore with $count small PDF payloads', () async {
      final backup = await _makeBackup(temp, withFolder: true, documentCount: count);
      final timer = Stopwatch()..start();
      expect(await service.restoreBackup(backup, confirm: (_) async => true), count);
      expect((await db.rawQuery('SELECT COUNT(*) AS count FROM documents')).single['count'], count);
      expect(await db.query('folders'), hasLength(1));
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      // Fixture throughput only, not a real-device/large-PDF certification.
      // ignore: avoid_print
      print('Restore fixture: $count PDFs in ${timer.elapsedMilliseconds} ms');
    }, timeout: const Timeout(Duration(minutes: 5)));
  }

  test('schema upgrade creates the Smart Collections table and index', () async {
    final tables = await db.query(
      'sqlite_master',
      columns: ['name'],
      where: "type = 'table' AND name = ?",
      whereArgs: ['smart_collections'],
    );
    expect(tables, hasLength(1));
    final indexes = await db.query(
      'sqlite_master',
      columns: ['name'],
      where: "type = 'index' AND name = ?",
      whereArgs: ['idx_smart_collections_name'],
    );
    expect(indexes, hasLength(1));
  });

  test('Merge restores PDFs and remaps an existing document ID collision', () async {
    await _insertExistingDocument(
      db,
      pdfFile: await _makeExistingPdf(temp),
    );
    final backup = await _makeBackup(temp);
    final restored = await service.restoreBackup(
      backup, confirm: (_) async => true, mode: BackupRestoreMode.merge,
    );
    expect(restored, 1);
    final documents = await db.query('documents', orderBy: 'id');
    expect(documents, hasLength(2));
    final imported = documents.singleWhere((row) => row['id'] != 'document-1');
    // Fixed legacy UUIDv5 vector, independently computed using the RFC URL
    // namespace and DocsGrid/document/restore-test/document-1.
    expect(imported['id'], 'ea018b0e-63d2-5671-9acf-fb0ef5f06faa');
    final restoredFile = File(imported['storage_uri'] as String);
    expect(await restoredFile.exists(), isTrue);
    expect(
      await sha256.bind(restoredFile.openRead()).first.then((digest) => digest.toString()),
      _pdfHash,
    );
  });

  test('major features survive real ZIP merge with colliding document identity', () async {
    final existing = await _makeExistingPdf(temp);
    await _insertExistingDocument(db, pdfFile: existing);
    final oldHash = (await sha256.bind(existing.openRead()).first).toString();
    final backup = await _makeBackup(temp, withFolder: true, withReminder: true,
        documentCount: 2, configureRows: (rows) {
      final documents = rows['documents']!;
      documents[0]['metadata_json'] = jsonEncode({
        'personal_notes_v1':'Policy note',
        'linked_documents_v1':['large-document-1'],
        'document_versions_v1':['document-1','large-document-1'],
      });
      documents[0]['expiry_date'] = '2035-01-10';
      documents[1]['metadata_json'] = jsonEncode({
        'document_versions_v1':['document-1','large-document-1'],
      });
      rows['settings']!.add({'key':QuickAccessRepository.settingsKey,
        'value_json':jsonEncode([{'kind':'folder','id':'folder-1'}]),
        'updated_at':'2026-01-01T00:00:00Z'});
    });
    expect(await service.restoreBackup(backup, confirm: (_) async => true,
        mode: BackupRestoreMode.merge),2);
    final records = await db.query('documents');
    expect(records,hasLength(3));
    final imported = records.singleWhere((r) => r['sha256'] == _pdfHash);
    final id = imported['id'] as String;
    expect(id,isNot('document-1'));
    final profile = DocumentProfileRepository(database: AppDatabase.forTesting(() async => db));
    final current = await profile.read(id);
    expect(current.notes,'Policy note');
    expect(current.expiry,DateTime(2035,1,10));
    expect(current.links,['large-document-1']);
    expect(current.versions,[id,'large-document-1']);
    expect((await profile.read('large-document-1')).versions,[id,'large-document-1']);
    final pins = await QuickAccessRepository(database: AppDatabase.forTesting(() async => db)).list();
    expect(pins.single.name,'Insurance');
    expect(pins.single.available,isTrue);
    expect((await db.query('reminders',where:'id = ?',whereArgs:['reminder-1'])).single['document_id'],id);
    expect((await sha256.bind(existing.openRead()).first).toString(),oldHash);
    expect(await db.rawQuery('PRAGMA foreign_key_check'),isEmpty);
    expect(await service.restoreBackup(backup, confirm: (_) async => true,
        mode: BackupRestoreMode.merge),0);
    expect((await db.query('documents')).length,3);
  });

  test('production full export and ZIP restore round trip preserves major feature metadata and PDF hashes', () async {
    SharedPreferences.setMockInitialValues({});
    final first = await _makeBackup(temp, withFolder: true, documentCount: 2);
    expect(await service.restoreBackup(first, confirm: (_) async => true),2);
    final database = AppDatabase.forTesting(() async => db);
    final profile = DocumentProfileRepository(database: database);
    final pins = QuickAccessRepository(database: database);
    await profile.saveNotes('document-1','Persist this note');
    await profile.saveExpiry('document-1',DateTime(2035,2,10));
    await profile.setLink('document-1','large-document-1',linked:true);
    await profile.addVersion('document-1','large-document-1',newer:false);
    await pins.pin(const QuickPin(PinKind.folder,'folder-1'));
    final hashes = {for (final row in await db.query('documents'))
      row['id']: row['sha256']};
    final exported = await service.createBackup();
    expect(await exported.exists(),isTrue);
    final targetDir = await Directory('${temp.path}/second_database').create();
    final originalDocuments = appDocuments;
    final originalPaths = {for (final row in await db.query('documents')) row['storage_uri']};
    appDocuments = await Directory('${temp.path}/restored_app_documents').create();
    final target = await _openV7Database(targetDir);
    try {
      final targetDb = AppDatabase.forTesting(() async => target);
      final targetService = DocumentToolsService(database: targetDb);
      // Fresh target database AND distinct physical root: require actual restore.
      expect(await targetService.restoreBackup(exported,confirm: (_) async => true),2);
      final recovered = await DocumentProfileRepository(database: targetDb).read('document-1');
      expect(recovered.notes,'Persist this note');
      expect(recovered.expiry,DateTime(2035,2,10));
      expect(recovered.links,['large-document-1']);
      expect(recovered.versions,['document-1','large-document-1']);
      expect((await QuickAccessRepository(database: targetDb).list()).single.id,'folder-1');
      for (final row in await target.query('documents')) {
        expect(row['sha256'],hashes[row['id']]);
        final raw = row['storage_uri'] as String;
        expect(originalPaths, isNot(contains(raw)));
        final file = raw.startsWith('file:') ? File.fromUri(Uri.parse(raw)) : File(raw);
        expect((await sha256.bind(file.openRead()).first).toString(),hashes[row['id']]);
      }
      expect(await target.rawQuery('PRAGMA foreign_key_check'),isEmpty);
    } finally {
      appDocuments = originalDocuments;
      await target.close();
    }
  });

  test('Merge remaps a folder ID already owned by a soft-deleted folder', () async {
    await db.insert('folders', {
      'id': 'folder-1', 'name': 'Old folder',
      'created_at': '2025-01-01T00:00:00Z',
      'updated_at': '2025-01-01T00:00:00Z',
      'deleted_at': '2025-02-01T00:00:00Z',
    });
    final backup = await _makeBackup(temp, withFolder: true);
    final restored = await service.restoreBackup(
      backup, confirm: (_) async => true, mode: BackupRestoreMode.merge,
    );
    expect(restored, 1);
    final folders = await db.query('folders', orderBy: 'id');
    expect(folders, hasLength(2));
    expect(
      folders.where((row) => row['id'] == 'folder-1' && row['deleted_at'] != null),
      hasLength(1),
    );
    final activeFolders = folders.where((row) => row['deleted_at'] == null).toList();
    expect(activeFolders, hasLength(1));
    expect(activeFolders.single['id'], isNot('folder-1'));
    // The new namespace API must preserve the exact historical folder ID.
    expect(activeFolders.single['id'], '81277eb3-5cec-58eb-8852-49182b84c413');
    final documents = await db.query('documents');
    expect(documents.single['folder_id'], activeFolders.single['id']);
  });

  test('Full Replacement removes nested old folders child-first and restores backup', () async {
    await db.insert('folders', {
      'id': 'old-root', 'name': 'Old', 'created_at': '2025-01-01',
      'updated_at': '2025-01-01',
    });
    await db.insert('folders', {
      'id': 'old-child', 'name': 'Child', 'parent_id': 'old-root',
      'created_at': '2025-01-01', 'updated_at': '2025-01-01',
    });
    final backup = await _makeBackup(temp);
    final restored = await service.restoreBackup(
      backup, confirm: (_) async => true, mode: BackupRestoreMode.fullReplacement,
    );
    expect(restored, 1);
    expect(await db.query('folders'), isEmpty);
    expect(await db.query('documents'), hasLength(1));
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });


  test('real SQLite A001/I001 restore uses parent PDF and new metadata',
      () async {
    final standalone = await _makeBackup(temp,
        withFolder: true, withReminder: true);
    final decoded = ZipDecoder().decodeBytes(await standalone.readAsBytes());
    final oldManifest = jsonDecode(utf8.decode(
        decoded.findFile('manifest.json')!.content as List<int>))
        as Map<String, dynamic>;
    final fullFolder = Directory('${temp.path}/Full/A001');
    await fullFolder.create(recursive: true);
    final fingerprints = [
      {
        'id': 'document-1', 'sha256': _pdfHash,
        'sizeBytes': _pdfBytes.length, 'modifiedMillis': 0,
        'deletedAt': null,
      },
    ];
    Future<void> writeSeries(String name, {
      required bool includePdf,
      required bool updatedName,
      required String? parent,
    }) async {
      final zip = Archive();
      final metadata = <Map<String, Object?>>[];
      for (final entry in decoded.files) {
        if (entry.name == 'manifest.json') continue;
        if (entry.name.startsWith('pdfs/')) {
          if (includePdf) {
            final bytes = entry.content as List<int>;
            zip.addFile(ArchiveFile(entry.name, bytes.length, bytes));
          }
          continue;
        }
        var bytes = entry.content as List<int>;
        if (entry.name == 'documents.json' && updatedName) {
          final rows = jsonDecode(utf8.decode(bytes)) as List;
          (rows.single as Map)['name'] = 'Updated Policy';
          bytes = utf8.encode(jsonEncode(rows));
        }
        zip.addFile(ArchiveFile(entry.name, bytes.length, bytes));
        metadata.add({
          'entry': entry.name,
          'sizeBytes': bytes.length,
          'sha256': sha256.convert(bytes).toString(),
        });
      }
      final manifest = <String, Object?>{
        ...oldManifest,
        'backupType': parent == null ? 'full' : 'incremental',
        'backupId': 'backup-$name',
        'seriesId': 'A001', 'backupName': name,
        'parentName': parent,
        'parentBackupId': parent == null ? null : 'backup-$parent',
        'metadataFiles': metadata,
        'files': includePdf ? oldManifest['files'] : <Object>[],
        'documentFingerprints': fingerprints,
        'deletedDocumentIds': <String>[],
      };
      final bytes = utf8.encode(jsonEncode(manifest));
      zip.addFile(ArchiveFile('manifest.json', bytes.length, bytes));
      await File('${fullFolder.path}/$name.zip')
          .writeAsBytes(ZipEncoder().encode(zip), flush: true);
    }
    await writeSeries('A001', includePdf: true,
        updatedName: false, parent: null);
    await writeSeries('I001', includePdf: false,
        updatedName: true, parent: 'A001');
    final incremental = File('${fullFolder.path}/I001.zip');
    final incArchive = ZipDecoder().decodeBytes(await incremental.readAsBytes());
    expect(incArchive.findFile('pdfs/document-1.pdf'), isNull);
    expect(await service.restoreBackup(incremental,
        confirm: (_) async => true), 1);
    final documents = await db.query('documents');
    final reminders = await db.query('reminders');
    expect(documents, hasLength(1));
    expect(documents.single['name'], 'Updated Policy');
    expect(reminders, hasLength(1));
    expect(reminders.single['document_id'], documents.single['id']);
  });

  test('real full Backup Restore updates Home cache on relaunch and later changes', () async {
    SharedPreferences.setMockInitialValues({});
    final cache = HomeDashboardCache();
    final repo = DocumentRepository(database: AppDatabase.forTesting(() async => db));
    final emptySummary = await repo.dashboardSummary();
    expect(emptySummary.documentCount, 0);
    await cache.saveSummary(
      documentCount: emptySummary.documentCount,
      favoriteCount: emptySummary.favoriteCount,
      totalBytes: emptySummary.totalBytes,
    );
    await cache.saveRecentNames([]);
    expect((await HomeDashboardCache().readSummary())?.documentCount, 0);

    // Use the same production restore service and migrated SQLite schema as
    // the existing backup/restore integration suite (not a mocked restore).
    final backup = await _makeBackup(temp);
    expect(await service.restoreBackup(
      backup, confirm: (_) async => true, mode: BackupRestoreMode.fullReplacement,
    ), 1);
    // Old presentation snapshot is still marked provisional; no cached
    // document IDs/paths/actions can be executed.
    expect((await HomeDashboardCache().readSummary())?.documentCount, 0);
    final restored = await repo.dashboardSummary();
    expect(restored.documentCount, 1);
    expect(restored.favoriteCount, 0);
    expect(restored.totalBytes, _pdfBytes.length);
    await cache.saveSummary(
      documentCount: restored.documentCount,
      favoriteCount: restored.favoriteCount,
      totalBytes: restored.totalBytes,
    );
    await cache.saveRecentNames(['Policy']);
    final afterRelaunch = HomeDashboardCache();
    expect((await afterRelaunch.readSummary())?.documentCount, 1);
    expect(await afterRelaunch.readRecentNames(), ['Policy']);

    // A real SQLite UPDATE increments the summary revision via the actual
    // trigger; the repository may not reuse its previous cached aggregate.
    await db.update('documents', {'is_favorite': 1},
        where: 'id = ?', whereArgs: ['document-1']);
    final starred = await repo.dashboardSummary();
    expect(starred.documentCount, 1);
    expect(starred.favoriteCount, 1);
    await cache.saveSummary(
      documentCount: starred.documentCount,
      favoriteCount: starred.favoriteCount,
      totalBytes: starred.totalBytes,
    );
    expect((await HomeDashboardCache().readSummary())?.favoriteCount, 1);

    // A soft deletion must not leave phantom PDF counts in the next snapshot.
    await db.update('documents', {'deleted_at': '2026-11-21T00:00:00Z'},
        where: 'id = ?', whereArgs: ['document-1']);
    final deleted = await repo.dashboardSummary();
    expect(deleted.documentCount, 0);
    expect(deleted.favoriteCount, 0);
    expect(deleted.totalBytes, 0);
    await cache.saveSummary(
      documentCount: deleted.documentCount,
      favoriteCount: deleted.favoriteCount,
      totalBytes: deleted.totalBytes,
    );
    await cache.saveRecentNames([]);
    final afterDeletionRelaunch = HomeDashboardCache();
    expect((await afterDeletionRelaunch.readSummary())?.documentCount, 0);
    expect((await afterDeletionRelaunch.readSummary())?.totalBytes, 0);
    expect(await afterDeletionRelaunch.readRecentNames(), isEmpty);
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
  });

  test('Selective Smart Collections restore saved filters without touching documents', () async {
    final backup = await _makeBackup(temp, withCollection: true);
    await service.restoreBackup(
      backup,
      confirm: (_) async => true,
      mode: BackupRestoreMode.selective,
      selection: {BackupRestoreSection.smartCollections},
    );
    final collections = await db.query('smart_collections');
    expect(collections, hasLength(1));
    expect(collections.single['name'], 'Recent policies');
    expect(collections.single['query_text'], 'policy');
    expect(collections.single['recent_only'], 1);
    expect(await db.query('documents'), isEmpty);
  });

  test('Selective reminders retain links to documents already on this device', () async {
    await _insertExistingDocument(
      db,
      pdfFile: await _makeExistingPdf(temp),
    );
    final backup = await _makeBackup(temp, withReminder: true);
    await service.restoreBackup(
      backup,
      confirm: (_) async => true,
      mode: BackupRestoreMode.selective,
      selection: {BackupRestoreSection.reminders},
    );
    final reminders = await db.query('reminders');
    expect(reminders, hasLength(1));
    expect(reminders.single['document_id'], 'document-1');
    expect(await db.query('documents'), hasLength(1));
  });

  test('failed database insert rolls back rows and cleans staged restore files', () async {
    await db.execute('''CREATE TRIGGER fail_restore_document
      BEFORE INSERT ON documents BEGIN SELECT RAISE(ABORT, 'forced restore failure'); END''');
    final backup = await _makeBackup(temp);
    await expectLater(
      service.restoreBackup(backup, confirm: (_) async => true),
      throwsA(anything),
    );
    expect(await db.query('documents'), isEmpty);
    final restoreRoot = Directory('${appDocuments.path}/DocsGrid/Library');
    if (await restoreRoot.exists()) {
      final remaining = await restoreRoot.list(recursive: true).where((entry) => entry is File).toList();
      expect(
        remaining,
        isEmpty,
        reason: 'Failed restores must remove only their newly staged PDFs; original directories survive.',
      );
    }
  });

  test('two Phone PDFs archived: empty folder stays shown until final Restore',
      () async {
    final phoneRoot = Directory('${temp.path}/phone-root');
    final originalFolder = Directory('${phoneRoot.path}/Work');
    await originalFolder.create(recursive: true);
    final rootUri = Uri.file(phoneRoot.path).toString();
    final roots = [
      {'uri': rootUri, 'name': 'Internal storage'},
    ];
    final a = File('${originalFolder.path}/January.pdf');
    final b = File('${originalFolder.path}/February.pdf');
    await a.writeAsString('%PDF-1.7 January original');
    await b.writeAsString('%PDF-1.7 February original');
    final aUri = Uri.file(a.path).toString();
    final bUri = Uri.file(b.path).toString();
    var storageAuthorized = true;

    String filePathFor(String uri) {
      final parsed = Uri.tryParse(uri);
      return parsed?.scheme == 'file' ? parsed!.toFilePath() : uri;
    }

    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'),
        (call) async {
      final args = call.arguments is Map
          ? Map<String, dynamic>.from(call.arguments as Map)
          : <String, dynamic>{};
      switch (call.method) {
        case 'getSelectedFolder':
          return null;
        case 'getAccessibleScanRoots':
          return storageAuthorized ? roots : <Map<String, String>>[];
        case 'copyPdfToPath':
          final source = File(filePathFor(args['sourceUri'] as String));
          await source.copy(args['destinationPath'] as String);
          return true;
        case 'sha256Pdf':
          return (await sha256.bind(File(
            filePathFor(args['uri'] as String)).openRead()).first).toString();
        case 'findChildUri':
          final target = File('${filePathFor(args['parentUri'] as String)}/${args['name']}');
          if (!await target.exists() && !await Directory(target.path).exists()) {
            throw PlatformException(code: 'NOT_FOUND', message: 'Not present');
          }
          return Uri.file(target.path).toString();
        case 'createDirectory':
          final target = Directory('${filePathFor(args['parentUri'] as String)}/${args['name']}');
          await target.create(recursive: false);
          return Uri.file(target.path).toString();
        case 'copyFileToStorage':
          final destination = File('${filePathFor(args['parentUri'] as String)}/${args['name']}');
          if (await destination.exists()) {
            throw StateError('Restore tried to overwrite a Phone PDF.');
          }
          await File(args['sourcePath'] as String).copy(destination.path);
          return Uri.file(destination.path).toString();
        case 'deletePdf':
          final file = File(filePathFor(args['uri'] as String));
          if (file.path == a.path || file.path == b.path) {
            expect(args['expectedSha256'], (await sha256.bind(file.openRead()).first).toString());
          }
          if (await file.exists()) await file.delete();
          return true;
        default:
          throw MissingPluginException('Unknown test storage call: ${call.method}');
      }
    });

    final repository = DocumentRepository(
      database: AppDatabase.forTesting(() async => db),
      phoneRootsForTesting: () async =>
          storageAuthorized ? roots : <Map<String, String>>[],
    );
    PhoneTrashOrigin origin(String sourceUri, String name) =>
        PhoneTrashOrigin(
          sourceUri: sourceUri,
          rootUri: rootUri,
          folderPath: 'Internal/Work',
          displayName: name,
        );

    expect(await repository.moveExternalPdfToTrash(
      sourceUri: aUri,
      displayName: 'January.pdf',
      origin: origin(aUri, 'January.pdf'),
    ), isTrue);
    expect(await repository.moveExternalPdfToTrash(
      sourceUri: bUri,
      displayName: 'February.pdf',
      origin: origin(bUri, 'February.pdf'),
    ), isTrue);
    expect(await a.exists(), isFalse);
    expect(await b.exists(), isFalse);
    expect(await originalFolder.exists(), isTrue,
        reason: 'Deleting the last PDF must not delete its Phone folder.');
    var trash = await repository.listTrash();
    expect(trash, hasLength(2));
    var placeholders = await repository.phoneTrashFolderEntries();
    expect(placeholders, hasLength(1));
    expect(placeholders.single['path'], 'Internal/Work');
    expect(placeholders.single['trashPdfCount'], 2);
    expect(placeholders.single['isPending'], isTrue);
    expect(await repository.list(), isEmpty,
        reason: 'Archived Phone copies must not leak into active Grid.');

    // Even if a file manager physically removes the empty folder, its
    // Recycle Bin-backed location survives and Restore recreates it under
    // the original approved Phone storage root.
    await originalFolder.delete();
    expect(await originalFolder.exists(), isFalse);

    // If the original SD/Phone access is temporarily unavailable, Restore
    // must be refused without removing the PDF from Recycle Bin.
    storageAuthorized = false;
    await expectLater(
      repository.restoreFromTrash(trash.first), throwsStateError,
    );
    expect(await repository.listTrash(), hasLength(2));
    expect(await a.exists(), isFalse);
    storageAuthorized = true;

    await repository.restoreFromTrash(
      trash.firstWhere((d) => d.name == 'January'),
    );
    expect(await a.readAsString(), '%PDF-1.7 January original');
    expect(await b.exists(), isFalse);
    trash = await repository.listTrash();
    expect(trash, hasLength(1));
    placeholders = await repository.phoneTrashFolderEntries();
    expect(placeholders.single['trashPdfCount'], 1);
    expect(await repository.list(), isEmpty,
        reason: 'Restored Phone PDF must not appear in Grid Storage.');

    await repository.restoreFromTrash(trash.single);
    expect(await b.readAsString(), '%PDF-1.7 February original');
    expect(await repository.listTrash(), isEmpty);
    expect(await repository.phoneTrashFolderEntries(), isEmpty,
        reason: 'The virtual folder hold ends when no archived PDFs remain.');
    expect(await repository.list(), isEmpty);
  });


  test('Phone Delete archives duplicate independently; Grid survives and Phone Restore works',
      () async {
    final phoneRoot = Directory('${temp.path}/phone-dup-root');
    final phoneFolder = Directory('${phoneRoot.path}/Work');
    await phoneFolder.create(recursive: true);
    final original = File('${phoneFolder.path}/Policy.pdf');
    await original.writeAsBytes(_pdfBytes, flush: true);
    final grid = File('${appDocuments.path}/GridPolicy.pdf');
    await grid.writeAsBytes(_pdfBytes, flush: true);
    await _insertExistingDocument(db, id: 'grid-policy', pdfFile: grid);
    final uri = Uri.file(original.path).toString();
    final rootUri = Uri.file(phoneRoot.path).toString();
    final roots = <Map<String, String>>[
      {'uri': rootUri, 'name': 'Internal storage'},
    ];
    String local(String value) {
      final parsed = Uri.tryParse(value);
      return parsed?.scheme == 'file' ? parsed!.toFilePath() : value;
    }
    var originalDeleteCount = 0;
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'),
        (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      switch (call.method) {
        case 'getSelectedFolder':
          return null;
        case 'copyPdfToPath':
          await File(local(args['sourceUri'] as String))
              .copy(args['destinationPath'] as String);
          return true;
        case 'samePhysicalPdf':
          return local(args['sourceUri'] as String) ==
              local(args['otherUri'] as String);
        case 'sha256Pdf':
          return (await sha256.bind(
            File(local(args['uri'] as String)).openRead()).first).toString();
        case 'findChildUri':
          final child = '${local(args['parentUri'] as String)}/${args['name']}';
          if (await File(child).exists() || await Directory(child).exists()) {
            return Uri.file(child).toString();
          }
          throw PlatformException(code: 'NOT_FOUND');
        case 'createDirectory':
          final directory = Directory(
            '${local(args['parentUri'] as String)}/${args['name']}');
          await directory.create(recursive: false);
          return directory.uri.toString();
        case 'copyFileToStorage':
          final destination = File(
            '${local(args['parentUri'] as String)}/${args['name']}');
          if (await destination.exists()) throw StateError('Overwrite refused');
          await File(args['sourcePath'] as String).copy(destination.path);
          return destination.uri.toString();
        case 'deletePdf':
          final target = File(local(args['uri'] as String));
          if (target.path == original.path) {
            expect(args['expectedSha256'], (await sha256.bind(target.openRead()).first).toString());
            originalDeleteCount++;
          }
          return target.exists().then((exists) async {
            if (exists) await target.delete();
            return exists;
          });
        default:
          throw MissingPluginException('Unexpected storage call ${call.method}');
      }
    });
    final repository = DocumentRepository(
      database: AppDatabase.forTesting(() async => db),
      phoneRootsForTesting: () async => roots,
    );
    final archived = await repository.moveExternalPdfToTrash(
      sourceUri: uri,
      displayName: 'Policy.pdf',
      origin: PhoneTrashOrigin(
        sourceUri: uri,
        rootUri: rootUri,
        folderPath: 'Internal/Work',
        displayName: 'Policy.pdf',
      ),
    );
    expect(archived, isTrue);
    expect(originalDeleteCount, 1);
    expect(await original.exists(), isFalse);
    expect(await grid.readAsBytes(), orderedEquals(_pdfBytes));
    final active = await db.query('documents', where: 'deleted_at IS NULL');
    expect(active, hasLength(1));
    expect(active.single['id'], 'grid-policy');
    final trash = await repository.listTrash();
    expect(trash, hasLength(1));
    expect(trash.single.storagePath, isNot(grid.path));
    expect(await File(trash.single.storagePath).readAsBytes(),
        orderedEquals(_pdfBytes));

    await repository.restoreFromTrash(trash.single);
    expect(await original.readAsBytes(), orderedEquals(_pdfBytes));
    expect(await grid.readAsBytes(), orderedEquals(_pdfBytes));
    expect(await repository.listTrash(), isEmpty);
    expect((await db.query('documents', where: 'deleted_at IS NULL')),
        hasLength(1));
  });

  test('Phone Delete refuses a file URI alias of the active Grid original',
      () async {
    final root = Directory('${temp.path}/phone-alias-root');
    final folder = Directory('${root.path}/Work');
    await folder.create(recursive: true);
    final shared = File('${folder.path}/Policy.pdf');
    await shared.writeAsBytes(_pdfBytes, flush: true);
    await _insertExistingDocument(db, id: 'grid-same-physical', pdfFile: shared);
    final uri = Uri.file(shared.path).toString();
    var originalDeleted = false;
    messenger.setMockMethodCallHandler(const MethodChannel('docsgrid/storage'),
        (call) async {
      final args = Map<String, dynamic>.from(call.arguments as Map);
      final method = call.method;
      if (method == 'getSelectedFolder') return null;
      if (method == 'copyPdfToPath') {
        await shared.copy(args['destinationPath'] as String);
        return true;
      }
      if (method == 'deletePdf') {
        final value = args['uri'] as String;
        if (value == uri) originalDeleted = true;
        return false;
      }
      throw MissingPluginException('Unexpected storage call $method');
    });
    final repository = DocumentRepository(
      database: AppDatabase.forTesting(() async => db));
    await expectLater(
      repository.moveExternalPdfToTrash(
        sourceUri: uri,
        displayName: 'Policy.pdf',
        origin: PhoneTrashOrigin(
          sourceUri: uri,
          rootUri: Uri.file(root.path).toString(),
          folderPath: 'Internal/Work',
          displayName: 'Policy.pdf',
        ),
      ),
      throwsStateError,
    );
    expect(originalDeleted, isFalse);
    expect(await shared.readAsBytes(), orderedEquals(_pdfBytes));
    expect((await db.query('documents', where: 'deleted_at IS NULL')),
        hasLength(1));
    expect(await repository.listTrash(), hasLength(1),
        reason: 'A verified duplicate is recoverable without touching the active Grid file.');
  });

  test('legacy Phone archive without origin is held in Trash, not sent to Grid',
      () async {
    final archive = File('${temp.path}/archive.pdf');
    await archive.writeAsString('%PDF-1.7 old archive');
    await db.insert('documents', {
      'id': 'old-phone-trash',
      'name': 'Legacy',
      'storage_uri': archive.path,
      'sha256': (await sha256.bind(archive.openRead()).first).toString(),
      'mime_type': 'application/pdf',
      'size_bytes': await archive.length(),
      'created_at': '2026-11-17T00:00:00Z',
      'updated_at': '2026-11-17T00:00:00Z',
      'deleted_at': '2026-11-17T01:00:00Z',
      'metadata_json': '{}',
      'source': 'phone_storage_recycle_bin',
    });
    final repository = DocumentRepository(
        database: AppDatabase.forTesting(() async => db));
    final old = (await repository.listTrash()).single;
    await expectLater(repository.restoreFromTrash(old), throwsStateError);
    expect(await repository.listTrash(), hasLength(1));
    expect(await archive.exists(), isTrue);
    expect(await repository.list(), isEmpty);
  });



  group('Pending restore groups with real archives and live SQLite state', () {
    const at = '2026-01-01T00:00:00Z';

    Future<File> metadataArchive() => _makeBackup(temp, withFolder: true,
      withReminder: true, withCollection: true, configureRows: (rows) {
        rows['categories']!.add({
          'id': 'audit-category', 'name': 'Audit custom category',
          'is_builtin': 0, 'created_at': at,
        });
        rows['tags']!.add({
          'id': 'audit-tag', 'name': 'Audit custom tag', 'created_at': at,
        });
        rows['documents']!.single['category_id'] = 'audit-category';
        rows['document_tags']!.add({'document_id': 'document-1', 'tag_id': 'audit-tag'});
        rows['history']!.addAll([
          {'id': 'audit-history-linked', 'document_id': 'document-1',
            'action': 'imported', 'details_json': '{}', 'created_at': at},
          {'id': 'audit-history-independent', 'document_id': null,
            'action': 'backup_created', 'details_json': '{}', 'created_at': at},
        ]);
        rows['settings']!.add({
          'key': 'audit_custom_setting', 'value_json': '"archive value"', 'updated_at': at,
        });
        rows['document_text_index']!.add({
          'document_id': 'document-1', 'extracted_text': 'Verified policy index',
          'indexed_at': at, 'page_count': 1,
        });
      });

    for (final (section, table, column, id) in [
      (BackupRestoreSection.folders, 'folders', 'id', 'folder-1'),
      (BackupRestoreSection.categories, 'categories', 'id', 'audit-category'),
      (BackupRestoreSection.tags, 'tags', 'id', 'audit-tag'),
      (BackupRestoreSection.settings, 'settings', 'key', 'audit_custom_setting'),
    ]) {
      test('Selective $section restores only requested metadata and does not create PDF payloads', () async {
        final archive = await metadataArchive();
        final bytes = await archive.readAsBytes();
        final result = await service.restoreBackup(archive,
            confirm: (_) async => true, mode: BackupRestoreMode.selective,
            selection: {section});
        expect(result, 0);
        expect(await db.query(table, where: '$column = ?', whereArgs: [id]), hasLength(1));
        expect(await db.query('documents'), isEmpty);
        expect(await db.query('document_tags'), isEmpty);
        expect(await db.query('reminders'), isEmpty);
        expect(await db.query('document_text_index'), isEmpty);
        if (table != 'folders') {
          expect(await db.query('folders'), isEmpty);
        }
        if (table != 'categories') {
          expect(await db.query('categories', where: 'id = ?', whereArgs: ['audit-category']), isEmpty);
        }
        if (table != 'tags') {
          expect(await db.query('tags', where: 'id = ?', whereArgs: ['audit-tag']), isEmpty);
        }
        if (table != 'settings') {
          expect(await db.query('settings', where: 'key = ?', whereArgs: ['audit_custom_setting']), isEmpty);
        }
        expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
        expect(await archive.readAsBytes(), bytes);
      });
    }

    test('Selective history retains independent events but excludes orphan document references', () async {
      final archive = await metadataArchive();
      expect(await service.restoreBackup(archive, confirm: (_) async => true,
          mode: BackupRestoreMode.selective, selection: {BackupRestoreSection.history}), 0);
      expect(await db.query('history', where: 'id = ?', whereArgs: ['audit-history-independent']),
          hasLength(1));
      expect(await db.query('history', where: 'id = ?', whereArgs: ['audit-history-linked']),
          isEmpty);
      expect(await db.query('documents'), isEmpty);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });

    test('Selective history retains document link when matching live document is present', () async {
      final source = await _makeExistingPdf(temp);
      final bytes = await source.readAsBytes();
      await _insertExistingDocument(db, pdfFile: source);
      final before = await db.query('documents');
      final archive = await metadataArchive();
      expect(await service.restoreBackup(archive, confirm: (_) async => true,
          mode: BackupRestoreMode.selective, selection: {BackupRestoreSection.history}), 0);
      final history = (await db.query('history', where: 'id = ?',
          whereArgs: ['audit-history-linked'])).single;
      expect(history['document_id'], 'document-1');
      expect(await db.query('documents'), before);
      expect(await source.readAsBytes(), bytes);
    });

    test('Selective reminders excludes linked entries if corresponding live documents are absent', () async {
      final archive = await metadataArchive();
      expect(await service.restoreBackup(archive, confirm: (_) async => true,
          mode: BackupRestoreMode.selective, selection: {BackupRestoreSection.reminders}), 0);
      expect(await db.query('reminders'), isEmpty);
      expect(await db.query('documents'), isEmpty);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });

    test('Selective OCR restore brings required document, verified bytes, folder and label relationships', () async {
      final archive = await metadataArchive();
      expect(await service.restoreBackup(archive, confirm: (_) async => true,
          mode: BackupRestoreMode.selective, selection: {BackupRestoreSection.ocrIndexes}), 1);
      final row = (await db.query('documents')).single;
      expect(row['id'], 'document-1');
      expect(row['folder_id'], 'folder-1');
      expect(row['category_id'], 'audit-category');
      expect(await File(row['storage_uri'] as String).readAsBytes(), _pdfBytes);
      expect((await db.query('document_tags')).single['tag_id'], 'audit-tag');
      final index = (await db.query('document_text_index')).single;
      expect(index['document_id'], 'document-1');
      expect(index['extracted_text'], 'Verified policy index');
      expect(await db.query('reminders'), isEmpty);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });

    test('Selective documents restores document labels but excludes unselected OCR and reminder metadata', () async {
      final archive = await metadataArchive();
      expect(await service.restoreBackup(archive, confirm: (_) async => true,
          mode: BackupRestoreMode.selective, selection: {BackupRestoreSection.documents}), 1);
      final row = (await db.query('documents')).single;
      expect(row['category_id'], 'audit-category');
      expect(row['folder_id'], 'folder-1');
      expect(await File(row['storage_uri'] as String).readAsBytes(), _pdfBytes);
      expect((await db.query('document_tags')).single['tag_id'], 'audit-tag');
      expect(await db.query('document_text_index'), isEmpty);
      expect(await db.query('reminders'), isEmpty);
      expect(await db.query('smart_collections'), isEmpty);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    });

    test('Selective settings never overwrite configured live preference', () async {
      await db.insert('settings', {
        'key': 'audit_custom_setting', 'value_json': '"live value"', 'updated_at': at,
      });
      final archive = await metadataArchive();
      expect(await service.restoreBackup(archive, confirm: (_) async => true,
          mode: BackupRestoreMode.selective, selection: {BackupRestoreSection.settings}), 0);
      final setting = (await db.query('settings', where: 'key = ?',
          whereArgs: ['audit_custom_setting'])).single;
      expect(setting['value_json'], '"live value"');
      expect(await db.query('documents'), isEmpty);
    });

    test('History ID conflict fails atomically and leaves independent live event unchanged', () async {
      await db.insert('history', {
        'id': 'audit-history-independent', 'document_id': null,
        'action': 'different_live_action', 'details_json': '{}', 'created_at': at,
      });
      final before = await db.query('history');
      final archive = await metadataArchive();
      final bytes = await archive.readAsBytes();
      await expectLater(service.restoreBackup(archive, confirm: (_) async => true,
          mode: BackupRestoreMode.selective, selection: {BackupRestoreSection.history}),
          throwsStateError);
      expect(await db.query('history'), before);
      expect(await db.query('documents'), isEmpty);
      expect(await archive.readAsBytes(), bytes);
    });

    test('Declined restore preview with multiple metadata groups retains current database', () async {
      final source = await _makeExistingPdf(temp);
      await _insertExistingDocument(db, pdfFile: source);
      final before = await db.query('documents');
      final bytes = await source.readAsBytes();
      final archive = await metadataArchive();
      var previews = 0;
      final result = await service.restoreBackup(archive,
          confirm: (_) async => true,
          confirmPlan: (plan) async {
            previews++;
            expect(plan['documents'], 1);
            return false;
          });
      expect(result, isNull);
      expect(previews, 1);
      expect(await db.query('documents'), before);
      expect(await source.readAsBytes(), bytes);
      expect(await db.query('reminders'), isEmpty);
      expect(await db.query('document_text_index'), isEmpty);
    });
  });

}
