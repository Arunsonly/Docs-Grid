import 'dart:io';
import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'dart:convert';

import 'package:archive/archive.dart';
import 'support/audit_file_picker.dart';

import 'package:docs_grid/features/tools/backup_chain.dart';
import 'package:docs_grid/features/tools/document_tools_screen.dart';
import 'package:docs_grid/features/tools/document_tools_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Archive extends Fake implements File {
  @override
  String get path => '/fixture/DocsGrid_coverage.zip';
  @override
  Future<int> length() async => 2048;
}

class _BackupService extends DocumentToolsService {
  final archives = <BackupChainUsage>[
    const BackupChainUsage('A001', 2048, 2),
    const BackupChainUsage('A002', 4096, 1),
  ];
  final deleted = <String>[];
  final shared = <String>[];
  int previews = 0;
  int fullCreates = 0;
  bool failPreview = false;
  bool failUsage = false;
  bool failCreate = false;
  bool failDatabase = false;
  final databaseRequests = <bool>[];
  final sharedFiles = <String>[];
  bool failScan = false;
  bool failRestore = false;
  bool failSnapshot = false;
  bool failPublication = false;
  bool published = false;
  int publishCalls = 0;
  String? scannedFolder;
  String? scannedDocuments;
  bool failExport = false;
  String? snapshot = 'verified-snapshot';
  bool archivesAvailable = true;
  int verifies = 0;
  int snapshotRestores = 0;
  int archiveRestores = 0;
  int scans = 0;
  Map<String, String>? receivedSource;
  final exported = <String>[];
  final scanResult = <String, int>{'added': 3, 'relinked': 1,
    'duplicates': 2, 'failed': 0, 'folders': 1};


  int zipCalls = 0;
  BackupRestoreMode? zipMode;
  Set<BackupRestoreSection>? zipSelection;
  String? zipPath;
  List<int>? zipBytes;
  int zipResult = 2;
  Object? zipError;

  @override
  Future<int?> restoreBackup(
    File zipFile, {
    Future<bool> Function(int)? confirm,
    Future<bool> Function(Map<String, int>)? confirmPlan,
    BackupRestoreMode mode = BackupRestoreMode.merge,
    Set<BackupRestoreSection>? selection,
    void Function(String)? onProgress,
  }) async {
    zipCalls++;
    zipMode = mode;
    zipSelection = selection;
    zipPath = zipFile.path;
    zipBytes = zipFile.readAsBytesSync();
    final error = zipError;
    if (error != null) {
      throw error;
    }
    onProgress?.call('Validating ZIP contents and PDF checksums…');
    if (await confirm?.call(zipResult) != true) {
      return null;
    }
    if (await confirmPlan?.call({
      'folders': 1, 'matchedFolders': 0, 'newFolders': 1,
      'documents': 2, 'verifiedPdfs': 0, 'newPdfs': zipResult,
      'needsRelinking': 0, 'conflicts': 0,
    }) != true) {
      return null;
    }
    onProgress?.call('Restoring verified records');
    return zipResult;
  }

  @override
  Future<String?> verifyLatestPortableMetadataSnapshot({Map<String, String>? sourceLocations}) async {
    verifies++;
    receivedSource = sourceLocations;
    return snapshot;
  }

  @override
  Future<Map<String, int>> restoreLatestPortableMetadataSnapshot({
    void Function(int, int)? onProgress, Map<String, String>? sourceLocations,
  }) async {
    snapshotRestores++;
    receivedSource = sourceLocations;
    if (failRestore || failSnapshot) throw StateError('Fixture restore failed');
    onProgress?.call(1, 2);
    onProgress?.call(2, 2);
    return {'documentsAdded': 2, 'documentsLinked': 1, 'pdfsMissing': 1,
      'folders': 1, 'categories': 1};
  }

  @override
  Future<List<File>> listPortableBackupArchives({Map<String, String>? sourceLocations}) async {
    receivedSource = sourceLocations;
    return archivesAvailable ? [_Archive()] : [];
  }

  @override
  Future<int?> restoreNewestPortableBackup({
    Future<bool> Function(int)? confirm,
    Future<bool> Function(Map<String, int>)? confirmPlan,
    Map<String, String>? sourceLocations,
  }) async {
    archiveRestores++;
    receivedSource = sourceLocations;
    if (failRestore) throw StateError('Fixture restore failed');
    if (await confirmPlan?.call({'folders': 1, 'matchedFolders': 1, 'newFolders': 0,
      'documents': 2, 'verifiedPdfs': 1, 'newPdfs': 1, 'needsRelinking': 0,
      'conflicts': 0}) != true) {
      return null;
    }
    if (await confirm?.call(2) != true) return null;
    return 2;
  }

  @override
  Future<Map<String, int>> recoverLoosePortablePdfs({
    void Function(int, int)? onProgress,
    void Function(String, Object)? onFailure,
    String? additionalFolderUri, String? additionalDocumentsUri,
  }) async {
    scans++;
    scannedFolder = additionalFolderUri;
    scannedDocuments = additionalDocumentsUri;
    if (failScan) throw StateError('Fixture scan unavailable');
    onProgress?.call(0, 3);
    onProgress?.call(3, 3);
    if ((scanResult['failed'] ?? 0) > 0) {
      onFailure?.call('Reading PDF', StateError('Fixture read failed'));
    }
    return scanResult;
  }

  @override
  Future<int> exportManualBackupSeries(String id, String destinationTreeUri) async {
    if (failExport) throw StateError('Fixture export failed');
    exported.add('$id:$destinationTreeUri');
    return 2048;
  }

  @override
  Future<List<BackupChainUsage>> manualBackupUsage() async {
    if (failUsage) throw StateError('Fixture storage unavailable');
    return List.of(archives);
  }

  @override
  Future<Map<String, int>> fullBackupPreview() async {
    previews++;
    if (failPreview) throw StateError('Fixture preview failure');
    return {'documents': 3, 'folders': 2, 'categories': 1,
      'tags': 1, 'reminders': 1, 'pdfBytes': 2048,
      'availableBytes': 1073741824};
  }

  @override
  Future<File> createStandaloneFullBackup({
    void Function(int, int)? onProgress,
    void Function(String)? onStage,
  }) async {
    fullCreates++;
    if (failCreate) throw StateError('Fixture ZIP verification failed');
    onStage?.call('Checking PDFs');
    onProgress?.call(0, 0);
    onProgress?.call(1, 3);
    onProgress?.call(3, 3);
    return _Archive();
  }

  @override
  Future<File> createBackup({void Function(int,int)? onProgress,
    bool includePdfs = true, bool backgroundSafe = false, bool rescueCheckpoint = false}) async {
    databaseRequests.add(includePdfs);
    if (failDatabase) throw StateError('Fixture database backup failed');
    return _Archive();
  }

  @override
  Future<bool> publishIosRecoveryArchive(File archive) async {
    publishCalls++;
    if (failPublication) throw StateError('Fixture external verification failed');
    return published;
  }

  @override
  Future<void> shareFile(String path, {String? text}) async {
    sharedFiles.add(path);
  }

  @override
  Future<int> deleteManualBackupSeries(String seriesId) async {
    deleted.add(seriesId);
    final item = archives.singleWhere((a) => a.name == seriesId);
    archives.remove(item);
    return item.bytes;
  }

  @override
  Future<void> shareManualBackupSeries(String seriesId) async {
    shared.add(seriesId);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> open(WidgetTester tester, _BackupService service, {
    String? quickAction, Map<String, String>? source,
    TargetPlatform? platform, StorageLocationService? storage,
  }) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DocumentToolsScreen(
      service: service, forceAndroidBackupForTesting: true,
      quickAction: quickAction, initialRecoverySource: source,
      platformForTesting: platform, storageForTesting: storage,
    ))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    // While a confirmation is open the real screen retains an indeterminate
    // busy indicator. Advance the route transition without waiting for that
    // intentionally continuous animation to finish.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
  }

  testWidgets('Full backup preview cancellation performs no archive mutation', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.text('Create Backup'));
    expect(find.text('Create Full Backup'), findsOneWidget);
    expect(find.text('Available storage'), findsOneWidget);
    expect(find.text('1.00 GB'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect(service.previews, 1);
    expect(service.fullCreates, 0);
    expect(service.deleted, isEmpty);
    expect(find.text('Create Full Backup'), findsNothing);
  });

  testWidgets('Full backup confirmation uses verified archive and retains it when Done is selected', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.text('Create Backup'));
    final confirm = find.descendant(of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Create Backup'));
    expect(confirm, findsOneWidget);
    await tap(tester, confirm);
    expect(find.text('Backup Successful'), findsOneWidget);
    expect(find.textContaining('DocsGrid_coverage.zip'), findsWidgets);
    await tap(tester, find.text('Done'));
    expect(service.fullCreates, 1);
    expect(service.deleted, isEmpty);
    expect(service.shared, isEmpty);
    expect(find.text('Backup Successful'), findsNothing);
  });


  testWidgets('ABC dismiss cleanup before deleting archives',(t) async {
    final service=_BackupService();
    await open(t,service);
    await tap(t,find.text('Clean'));
    await tap(t,find.text('Select All'));
    await tap(t,find.text('Cancel'));
    expect(service.deleted,isEmpty);
    expect(service.archives,hasLength(2));
  });

  testWidgets('Cleaning backups needs a second confirmation and deletes only selected archive', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.text('Clean'));
    expect(find.text('Clean Backups'), findsOneWidget);
    final delete = find.widgetWithText(FilledButton, 'Delete Selected');
    expect(tester.widget<FilledButton>(delete).onPressed, isNull);
    await tap(tester, find.text('Select All'));
    expect(find.textContaining('Selected: 2'), findsOneWidget);
    await tap(tester, find.text('A002'));
    expect(find.textContaining('Selected: 1'), findsOneWidget);
    await tap(tester, delete);
    expect(find.text('Delete selected backups?'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect(service.deleted, isEmpty);
    await tap(tester, find.text('Clean'));
    await tap(tester, find.text('A001'));
    await tap(tester, delete);
    await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
    expect(service.deleted, ['A001']);
    expect(service.archives.single.name, 'A002');
    expect(find.textContaining('Deleted 1 backup(s)'), findsOneWidget);
  });

  testWidgets('Export selects the requested archive without removing its original', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.text('Export'));
    await tap(tester, find.text('A002'));
    await tap(tester, find.text('Continue'));
    await tap(tester, find.text('Share Backup'));
    expect(service.shared, ['A002']);
    expect(service.deleted, isEmpty);
    expect(service.archives, hasLength(2));
  });

  testWidgets('Empty archive library disables export and offers non-destructive clean close', (tester) async {
    final service = _BackupService()..archives.clear();
    await open(tester, service);
    await tap(tester, find.text('Clean'));
    expect(find.text('No manual backups to clean.'), findsOneWidget);
    await tap(tester, find.text('Close'));
    await tap(tester, find.text('Export'));
    expect(find.text('No manual backups available.'), findsOneWidget);
    expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue')).onPressed, isNull);
    await tap(tester, find.text('Cancel'));
    expect(service.deleted, isEmpty);
    expect(service.shared, isEmpty);
  });

  testWidgets('Unavailable archive storage prevents exporting unverified backups', (tester) async {
    final service = _BackupService()..failUsage = true;
    await open(tester, service);
    await tap(tester, find.text('Export'));
    expect(find.text('Backup storage could not be read. Try again.'), findsOneWidget);
    expect(service.shared, isEmpty);
    expect(service.deleted, isEmpty);
  });

  testWidgets('Emergency recovery exposes safe sources without starting on cancellation', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.byKey(const ValueKey('tour-emergency-recovery')));
    expect(find.text('Scan DocsGrid Storage'), findsOneWidget);
    expect(find.text('Choose Folder'), findsOneWidget);
    expect(find.text('PDF folder'), findsOneWidget);
    await tap(tester, find.text('Older backup formats'));
    expect(find.text('Incremental series folder'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(service.fullCreates, 0);
    expect(service.deleted, isEmpty);
  });

  const oldSource = {'libraryUri': 'content://fixture/library',
    'documentsUri': 'content://fixture/documents'};
  Finder dialogText(String label) => find.descendant(of: find.byType(AlertDialog), matching: find.text(label));

  testWidgets('Backup preview failure never starts a ZIP or reports success', (tester) async {
    final service = _BackupService()..failPreview = true;
    await open(tester, service);
    await tap(tester, find.text('Create Backup'));
    expect(service.previews, 1);
    expect(service.fullCreates, 0);
    expect(find.text('Backup Successful'), findsNothing);
    expect(find.textContaining('Could not complete this action'), findsOneWidget);
  });

  testWidgets('ZIP verification failure retains previous archives and never offers export', (tester) async {
    final service = _BackupService()..failCreate = true;
    await open(tester, service);
    await tap(tester, find.text('Create Backup'));
    await tap(tester, dialogText('Create Backup'));
    expect(service.fullCreates, 1);
    expect(service.archives, hasLength(2));
    expect(service.deleted, isEmpty);
    expect(find.text('Backup Successful'), findsNothing);
    expect(find.textContaining('Could not complete this action'), findsOneWidget);
  });

  testWidgets('Export Now forwards the verified archive name to share', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.text('Create Backup'));
    await tap(tester, dialogText('Create Backup'));
    await tap(tester, find.text('Export Now'));
    await tap(tester, find.text('Share Backup'));
    expect(service.shared, ['DocsGrid_coverage.zip']);
    expect(service.deleted, isEmpty);
  });

  testWidgets('Selected recovery snapshot cancellation preserves current data', (tester) async {
    final service = _BackupService();
    await open(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
    expect(find.text('Restore DocsGrid folder data?'), findsOneWidget);
    expect(service.receivedSource, oldSource);
    await tap(tester, find.text('Cancel'));
    expect(service.verifies, 1);
    expect(service.snapshotRestores, 0);
    expect(service.scans, 0);
  });

  testWidgets('Selected snapshot restore reports additional PDFs separately', (tester) async {
    final service = _BackupService();
    await open(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
    await tap(tester, dialogText('Restore'));
    expect(dialogText('Recovery completed'), findsOneWidget);
    expect(dialogText('Document entries added'), findsOneWidget);
    expect(dialogText('Additional PDFs found'), findsOneWidget);
    expect(dialogText('Original source PDFs were kept.'), findsOneWidget);
    await tap(tester, find.text('View details'));
    expect(find.byKey(const ValueKey('recovery-result-details')), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(service.snapshotRestores, 1);
    expect(service.scans, 1);
    expect(service.receivedSource, oldSource);
  });

  testWidgets('Additional scan failure does not hide successful metadata restore', (tester) async {
    final service = _BackupService()..failScan = true;
    await open(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
    await tap(tester, dialogText('Restore'));
    expect(dialogText('Recovery partially completed'), findsOneWidget);
    await tap(tester, find.text('View details'));
    expect(find.byKey(const ValueKey('recovery-result-details')), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(service.snapshotRestores, 1);
    expect(service.scans, 1);
  });

  testWidgets('Old source with no snapshot uses verified ZIP preview before restoration', (tester) async {
    final service = _BackupService()..snapshot = null;
    await open(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
    expect(dialogText('Review what will be restored'), findsOneWidget);
    await tap(tester, find.text('Apply restore'));
    expect(dialogText('Restore latest backup?'), findsOneWidget);
    await tap(tester, dialogText('Restore'));
    expect(dialogText('Recovery completed'), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(service.snapshotRestores, 0);
    expect(service.archiveRestores, 1);
    expect(service.receivedSource, oldSource);
  });

  testWidgets('Old ZIP preview cancellation stops before final confirmation', (tester) async {
    final service = _BackupService()..snapshot = null;
    await open(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
    await tap(tester, find.text('Cancel'));
    expect(find.text('Restore latest backup?'), findsNothing);
    expect(find.text('Recovery completed'), findsNothing);
    expect(service.archiveRestores, 1);
    expect(service.scans, 0);
  });


  for(final corrupt in [false,true]){
    testWidgets('ABC cancel restore before applying files corrupt=$corrupt',(t) async {
      final service=_BackupService()..snapshot=null..failRestore=corrupt;
      await open(t,service,quickAction:'restore_latest_backup');
      if(!corrupt){await tap(t,find.text('Apply restore'));}
      expect(dialogText(corrupt?'No backup with recoverable data found':'Restore latest backup?'),findsOneWidget);
      await tap(t,find.text('Cancel'));
      expect(service.scans,0);
      expect(dialogText('Recovery completed'),findsNothing);
    });
  }

  testWidgets('Failed latest archive offers safe loose PDF recovery', (tester) async {
    final service = _BackupService()..failRestore = true;
    await open(tester, service, quickAction: 'restore_latest_backup');
    expect(dialogText('No backup with recoverable data found'), findsOneWidget);
    await tap(tester, find.text('Find DocsGrid PDFs'));
    expect(dialogText('Recovery completed'), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(service.scans, 1);
  });

  testWidgets('Missing latest archive reports failure without importing unverified files', (tester) async {
    final service = _BackupService()..archivesAvailable = false;
    await open(tester, service, quickAction: 'restore_latest_backup');
    expect(dialogText('Recovery failed'), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(service.archiveRestores, 0);
    expect(service.scans, 0);
  });

  testWidgets('External A-series discovery directs user to chain picker, not unsafe restore', (tester) async {
    final service = _BackupService()..snapshot = null;
    const storage = MethodChannel('docsgrid/storage');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(storage, (call) async {
      expect(call.method, 'listDirectory');
      return [{'name': 'A001', 'uri': 'content://fixture/full/A001', 'isDirectory': true}];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    await open(tester, service, quickAction: 'restore_selected_portable',
        source: {...oldSource, 'fullBackupsUri': 'content://fixture/full'});
    expect(find.textContaining('An old A-series backup folder was found'), findsOneWidget);
    expect(service.archiveRestores, 0);
    expect(service.scans, 0);
    expect(service.snapshotRestores, 0);
  });



  testWidgets('Database backup Done saves metadata-only archive without sharing', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.text('Backup Now'));
    expect(find.text('Database Backup Successful'), findsOneWidget);
    expect(service.databaseRequests, [false]);
    await tap(tester, find.text('Done'));
    expect(service.sharedFiles, isEmpty);
    expect(service.deleted, isEmpty);
    expect(find.text('Database backup verified. PDF contents are not included.'), findsOneWidget);
  });

  testWidgets('Database backup Share sends only verified database archive', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.text('Backup Now'));
    await tap(tester, find.widgetWithText(FilledButton, 'Share Backup'));
    expect(service.databaseRequests, [false]);
    expect(service.sharedFiles, ['/fixture/DocsGrid_coverage.zip']);
    expect(service.deleted, isEmpty);
  });

  testWidgets('Database backup failure does not display successful archive or share it', (tester) async {
    final service = _BackupService()..failDatabase = true;
    await open(tester, service);
    await tap(tester, find.text('Backup Now'));
    expect(service.databaseRequests, [false]);
    expect(find.text('Database Backup Successful'), findsNothing);
    expect(find.textContaining('Could not complete this action'), findsOneWidget);
    expect(service.sharedFiles, isEmpty);
  });



  testWidgets('Export destination cancellation neither shares nor exports selected archive', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.text('Export'));
    await tap(tester, find.text('A001'));
    await tap(tester, find.text('Continue'));
    expect(find.text('Export to'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(service.shared, isEmpty);
    expect(service.exported, isEmpty);
    expect(service.archives, hasLength(2));
  });

  testWidgets('Desktop external-folder export fails safely without deleting archive', (tester) async {
    final service = _BackupService();
    await open(tester, service);
    await tap(tester, find.text('Export'));
    await tap(tester, find.text('A001'));
    await tap(tester, find.text('Continue'));
    await tap(tester, find.text('Save to folder'));
    expect(find.textContaining('Could not complete this action'), findsOneWidget);
    expect(service.exported, isEmpty);
    expect(service.deleted, isEmpty);
    expect(service.archives, hasLength(2));
  }, skip: !Platform.isLinux);

  testWidgets('Loose PDF recovery quick action reports recovered records without starting ZIP restore', (tester) async {
    final service = _BackupService();
    await open(tester, service, quickAction: 'recover_loose_pdfs');
    expect(find.text('Recovery completed'), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(service.scans, 1);
    expect(service.archiveRestores, 0);
    expect(service.snapshotRestores, 0);
    expect(service.deleted, isEmpty);
  });

  testWidgets('Loose PDF recovery failure displays failure instead of claiming successful recovery', (tester) async {
    final service = _BackupService()..failScan = true;
    await open(tester, service, quickAction: 'recover_loose_pdfs');
    expect(find.text('Recovery failed'), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(service.scans, 1);
    expect(service.archiveRestores, 0);
    expect(service.snapshotRestores, 0);
  });

  testWidgets('Selected source without verified snapshot or archive refuses desktop recovery', (tester) async {
    final service = _BackupService()..snapshot = null..archivesAvailable = false;
    await open(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
    expect(find.text('Recovery failed'), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(service.verifies, 1);
    expect(service.scans, 0);
    expect(service.archiveRestores, 0);
  }, skip: !Platform.isLinux);

  testWidgets('Failed selected snapshot on desktop does not report imported files or fall back silently', (tester) async {
    final service = _BackupService()..failRestore = true;
    await open(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
    await tap(tester, dialogText('Restore'));
    expect(find.text('Recovery failed'), findsOneWidget);
    await tap(tester, find.text('Done'));
    expect(service.snapshotRestores, 1);
    expect(service.scans, 0);
    expect(service.archiveRestores, 0);
  }, skip: !Platform.isLinux);



  group('Pending real ZIP chooser and restore-mode UI', () {
    Future<void> awaitView(WidgetTester tester, Finder finder) async {
      for (var i = 0; i < 150; i++) {
        if (finder.evaluate().length == 1) {
          return;
        }
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(finder, findsOneWidget);
    }

    File backupZip(String type) {
      final directory = Directory.systemTemp.createTempSync('docsgrid_ui_zip_');
      addTearDown(() {
        if (directory.existsSync()) {
          directory.deleteSync(recursive: true);
        }
      });
      final bytes = utf8.encode(jsonEncode({
        'format': 'DocsGridBackup', 'version': 1, 'backupType': type,
      }));
      final archive = Archive()..addFile(ArchiveFile('manifest.json', bytes.length, bytes));
      return File('${directory.path}/selected.zip')
          ..writeAsBytesSync(ZipEncoder().encode(archive));
    }

    // Keep real ZIP manifest decoding. The fake service replaces only the
    // subsequent restore engine so mode and confirmation contracts are observable.
    Future<File> selectZip(WidgetTester tester, _BackupService service, {
      String type = 'full',
    }) async {
      final file = backupZip(type);
      AuditFilePicker.install([AuditPickedFile.local(file, 'selected.zip')]);
      await open(tester, service);
      await tap(tester, find.byKey(const ValueKey('tour-restore-backup')));
      await awaitView(tester, find.text('Choose restore mode'));
      return file;
    }

    testWidgets('ZIP picker cancellation preserves backup state and never calls restore engine', (tester) async {
      final service = _BackupService();
      final picker = AuditFilePicker.install([]);
      await open(tester, service);
      await tap(tester, find.byKey(const ValueKey('tour-restore-backup')));
      await awaitView(tester, find.text('Restore cancelled. Nothing was changed.'));
      expect(picker.requests.single, ['zip']);
      expect(service.zipCalls, 0);
      expect(service.archives, hasLength(2));
    });

    testWidgets('ZIP restore mode cancellation never applies any archive', (tester) async {
      final service = _BackupService();
      final file = await selectZip(tester, service);
      final bytes = file.readAsBytesSync();
      await tap(tester, find.text('Cancel'));
      await awaitView(tester, find.text('Restore cancelled. Nothing was changed.'));
      expect(service.zipCalls, 0);
      expect(file.readAsBytesSync(), bytes);
    });

    for (final (modeLabel, mode, expectedText) in [
      ('Merge', BackupRestoreMode.merge, 'Existing records will be kept'),
      ('Full replacement', BackupRestoreMode.fullReplacement, 'first create a full safety backup'),
    ]) {
      testWidgets('ZIP $modeLabel requires explicit confirmation before applying archive', (tester) async {
        final service = _BackupService();
        final file = await selectZip(tester, service);
        final bytes = file.readAsBytesSync();
        await tap(tester, find.text(modeLabel));
        await awaitView(tester, find.text('Restore Full Backup?'));
        expect(find.textContaining(expectedText), findsOneWidget);
        await tap(tester, find.text('Cancel'));
        await awaitView(tester, find.text('Restore cancelled. Nothing was changed.'));
        expect(service.zipCalls, 1);
        expect(service.zipMode, mode);
        expect(file.readAsBytesSync(), bytes);
        expect(service.deleted, isEmpty);
      });

      testWidgets('ZIP $modeLabel sends selected mode and verified ZIP through both confirmations', (tester) async {
        final service = _BackupService();
        final file = await selectZip(tester, service);
        final bytes = file.readAsBytesSync();
        await tap(tester, find.text(modeLabel));
        await awaitView(tester, find.text('Restore Full Backup?'));
        await tap(tester, dialogText('Restore'));
        await awaitView(tester, dialogText('Restore Full Backup'));
        await tap(tester, find.text('Apply restore'));
        await awaitView(tester, dialogText('Recovery completed'));
        await tap(tester, find.text('Done'));
        expect(service.zipCalls, 1);
        expect(service.zipMode, mode);
        expect(service.zipSelection, isNull);
        expect(service.zipBytes, bytes);
        expect(file.readAsBytesSync(), bytes);
      });
    }

    testWidgets('Selective restore cancellation leaves engine untouched', (tester) async {
      final service = _BackupService();
      final file = await selectZip(tester, service);
      final bytes = file.readAsBytesSync();
      await tap(tester, find.text('Selective'));
      await awaitView(tester, find.text('Select data to restore'));
      await tap(tester, find.text('Cancel'));
      await awaitView(tester, find.text('Restore cancelled. Nothing was changed.'));
      expect(service.zipCalls, 0);
      expect(file.readAsBytesSync(), bytes);
    });

    testWidgets('Selective restore disables empty selection and forwards only chosen group', (tester) async {
      final service = _BackupService();
      final file = await selectZip(tester, service);
      await tap(tester, find.text('Selective'));
      await awaitView(tester, find.text('Select data to restore'));
      for (final label in ['PDFs and document records', 'Reminders', 'Activity and history', 'Settings']) {
        await tap(tester, find.widgetWithText(CheckboxListTile, label));
      }
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue')).onPressed, isNull);
      await tap(tester, find.widgetWithText(CheckboxListTile, 'Tags'));
      await tap(tester, find.text('Continue'));
      await awaitView(tester, find.text('Restore Full Backup?'));
      expect(find.textContaining('Only the data groups you selected'), findsOneWidget);
      await tap(tester, dialogText('Restore'));
      await awaitView(tester, dialogText('Restore Full Backup'));
      await tap(tester, find.text('Apply restore'));
      await awaitView(tester, dialogText('Recovery completed'));
      await tap(tester, find.text('Done'));
      expect(service.zipMode, BackupRestoreMode.selective);
      expect(service.zipSelection, {BackupRestoreSection.tags});
      expect(service.zipPath, file.path);
    });

    testWidgets('Database ZIP is labeled metadata-only and zero copied PDFs is valid', (tester) async {
      final service = _BackupService()..zipResult = 0;
      final file = await selectZip(tester, service, type: 'database');
      final bytes = file.readAsBytesSync();
      await tap(tester, find.text('Merge'));
      await awaitView(tester, find.text('Restore Database Backup?'));
      await tap(tester, dialogText('Restore'));
      await awaitView(tester, find.text('Restore Database Backup'));
      expect(find.textContaining('PDF contents are not included'), findsWidgets);
      await tap(tester, find.text('Apply restore'));
      await awaitView(tester, dialogText('Recovery completed'));
      expect(find.text('Database restore completed. No PDF files needed copying.'), findsOneWidget);
      await tap(tester, find.text('Done'));
      expect(service.zipBytes, bytes);
      expect(file.readAsBytesSync(), bytes);
    });

    testWidgets('Corrupt picked ZIP displays recovery failure before restore engine is called', (tester) async {
      final file = backupZip('full')..writeAsStringSync('not a ZIP');
      final service = _BackupService();
      AuditFilePicker.install([AuditPickedFile.local(file, 'bad.zip')]);
      await open(tester, service, quickAction: 'restore_zip');
      await awaitView(tester, dialogText('Recovery failed'));
      await tap(tester, find.text('Done'));
      expect(service.zipCalls, 0);
      expect(file.readAsStringSync(), 'not a ZIP');
    });

    for (final recover in [false, true]) {
      testWidgets('Readable but empty ZIP offers explicit PDF recovery choice: $recover', (tester) async {
        final service = _BackupService()
          ..zipError = StateError('This archive contains no user PDFs');
        final file = await selectZip(tester, service);
        final bytes = file.readAsBytesSync();
        await tap(tester, find.text('Merge'));
        await awaitView(tester, find.text('This backup has no Grid data'));
        await tap(tester, find.text(recover ? 'Recover existing PDFs' : 'Cancel'));
        await awaitView(tester, dialogText(recover ? 'Recovery completed' : 'Recovery failed'));
        await tap(tester, find.text('Done'));
        expect(service.scans, recover ? 1 : 0);
        expect(service.zipCalls, 1);
        expect(file.readAsBytesSync(), bytes);
      });
    }

    testWidgets('Pathless ZIP staging is removed after cancellation without changing original stream', (tester) async {
      final file = backupZip('full');
      final bytes = file.readAsBytesSync();
      final cache = file.parent;
      final service = _BackupService();
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(paths, (call) async {
        if (call.method == 'getTemporaryDirectory') {
          return cache.path;
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
      AuditFilePicker.install([AuditPickedFile.stream('stream.zip', bytes)]);
      await open(tester, service, quickAction: 'restore_zip');
      await awaitView(tester, find.text('Choose restore mode'));
      expect(cache.listSync().whereType<File>().where((f) => f.path.contains('/DocsGrid_restore_')),
          hasLength(1));
      await tap(tester, find.text('Cancel'));
      await awaitView(tester, find.text('Restore cancelled. Nothing was changed.'));
      for (var i = 0; i < 100 &&
          cache.listSync().whereType<File>().any((f) => f.path.contains('/DocsGrid_restore_')); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(cache.listSync().whereType<File>().where((f) => f.path.contains('/DocsGrid_restore_')), isEmpty);
      expect(file.readAsBytesSync(), bytes);
      expect(service.zipCalls, 0);
    });
  });



  group('Recovery platform orchestration with isolated native-channel service', () {
    const native = MethodChannel('docsgrid/storage');
    const oldSource = <String, String>{
      'rootUri': 'content://fixture/old',
      'databaseUri': 'content://fixture/old/database',
      'libraryUri': 'content://fixture/old/folders',
      'documentsUri': 'content://fixture/old/documents',
      'fullBackupsUri': 'content://fixture/old/archives',
    };
    const current = <String, String>{
      'rootUri': 'file:///fixture/current',
      'databaseUri': 'file:///fixture/current/database',
      'recoveryUri': 'file:///fixture/current/recovery',
      'libraryUri': 'file:///fixture/current/folders',
      'documentsUri': 'file:///fixture/current/documents',
    };
    const external = 'content://fixture/external';
    late List<MethodCall> calls;
    late StorageLocationService android;
    late StorageLocationService ios;
    bool allowed = false;
    bool permissionError = false;
    bool existingSeries = false;
    bool externalError = false;
    String? iosFolder;
    String? pickedExport;
    String? pickedPdfs;

    int count(String method) => calls.where((c) => c.method == method).length;

    setUp(() {
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
      calls = [];
      allowed = false;
      permissionError = false;
      existingSeries = false;
      externalError = false;
      iosFolder = null;
      pickedExport = null;
      pickedPdfs = null;
      android = StorageLocationService.forTesting(TargetPlatform.android);
      ios = StorageLocationService.forTesting(TargetPlatform.iOS);
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'hasAllFilesAccess':
            if (permissionError) throw PlatformException(code: 'UNAVAILABLE');
            return allowed;
          case 'requestAllFilesAccess':
            return false;
          case 'getPortableDataLocations':
            return current;
          case 'listDirectory':
            return existingSeries ? [
              {'uri': '${oldSource['fullBackupsUri']}/A001', 'name': 'A001', 'isDirectory': true},
            ] : <Object?>[];
          case 'chooseBackupExportFolder':
            return pickedExport == null ? null : {'uri': pickedExport, 'name': 'Export'};
          case 'choosePdfRecoveryFolder':
            return pickedPdfs == null ? null : {'uri': pickedPdfs, 'name': 'PDF source'};
          case 'getIosRecoveryDestination':
            if (externalError) throw PlatformException(code: 'REVOKED');
            return iosFolder == null ? null : {'uri': iosFolder, 'name': 'Recovery Files'};
          case 'chooseIosRecoveryDestination':
            iosFolder = external;
            externalError = false;
            return {'uri': external, 'name': 'Recovery Files'};
          case 'clearIosRecoveryDestination':
            iosFolder = null;
            externalError = false;
            return true;
          case 'chooseBackupChainFolder':
            return null;
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
    });

    Future<void> showAndroid(WidgetTester tester, _BackupService service,
        {String? quickAction, Map<String, String>? source}) =>
        open(tester, service, quickAction: quickAction, source: source,
          platform: TargetPlatform.android, storage: android);

    Future<void> showIos(WidgetTester tester, _BackupService service) =>
        open(tester, service, platform: TargetPlatform.iOS, storage: ios);

    Future<void> resume(WidgetTester tester) async {
      for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden,
          AppLifecycleState.paused, AppLifecycleState.hidden,
          AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
    }


    for(final option in ['Scan DocsGrid Storage','Choose Folder','PDF folder','Incremental series folder']){
      testWidgets('ABC Emergency Recovery opens $option and leaves the library intact on cancel',(t) async {
        final service=_BackupService();
        await showAndroid(t,service);
        await tap(t,find.text('Emergency Recovery'));
        if(option=='Incremental series folder'){
          await tap(t,find.text('Older backup formats'));
        }
        await tap(t,find.text(option));
        if(option=='PDF folder'){
          expect(count('choosePdfRecoveryFolder'),1);
        }else{
          expect(find.text(option=='Incremental series folder'?'ZIP restore needs storage access':'Allow storage access to restore'),findsOneWidget);
          await tap(t,find.text('Not now'));
        }
        expect(service.scans,0);
        expect(service.snapshotRestores,0);
        expect(count('requestAllFilesAccess'),0);
      });
    }
    testWidgets('Selected metadata recovery denied permission does not inspect or mutate source', (tester) async {
      final service = _BackupService();
      await showAndroid(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
      expect(find.text('Allow storage access to restore'), findsOneWidget);
      await tap(tester, find.text('Not now'));
      expect(service.verifies, 0);
      expect(service.snapshotRestores, 0);
      expect(service.scans, 0);
      expect(count('requestAllFilesAccess'), 0);
    });

    for (final grant in [false, true]) {
      testWidgets('Selected source stays intact when resuming storage permission: $grant', (tester) async {
        final service = _BackupService();
        await showAndroid(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
        await tap(tester, find.text('Open settings'));
        expect(count('requestAllFilesAccess'), 1);
        expect(service.verifies, 0);
        allowed = grant;
        await resume(tester);
        if (grant) {
          expect(find.text('Restore DocsGrid folder data?'), findsOneWidget);
          expect(service.receivedSource, oldSource);
          await tap(tester, find.text('Cancel'));
          expect(service.snapshotRestores, 0);
        } else {
          expect(find.textContaining('Storage access was not granted.'), findsOneWidget);
          expect(service.verifies, 0);
        }
        expect(service.scans, 0);
      });
    }

    testWidgets('ZIP permission preflight cannot open picker until granted', (tester) async {
      final service = _BackupService();
      final picker = AuditFilePicker.install([]);
      await showAndroid(tester, service, quickAction: 'restore_zip');
      expect(find.text('ZIP restore needs storage access'), findsOneWidget);
      await tap(tester, find.text('Not now'));
      expect(find.text('Restore cancelled. Nothing was changed.'), findsOneWidget);
      expect(picker.requests, isEmpty);
      expect(service.zipCalls, 0);
    });

    testWidgets('ZIP settings action requires a new user restore choice', (tester) async {
      final service = _BackupService();
      final picker = AuditFilePicker.install([]);
      await showAndroid(tester, service, quickAction: 'restore_zip');
      await tap(tester, find.text('Open settings'));
      expect(count('requestAllFilesAccess'), 1);
      allowed = true;
      await resume(tester);
      expect(picker.requests, isEmpty);
      expect(service.zipCalls, 0);
    });

    testWidgets('Old external A-series candidate is not treated as missing data', (tester) async {
      final service = _BackupService()..snapshot = null;
      allowed = true;
      existingSeries = true;
      await showAndroid(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
      expect(find.textContaining('An old A-series backup folder was found.'), findsOneWidget);
      expect(service.verifies, 1);
      expect(service.archiveRestores, 0);
      expect(service.scans, 0);
      expect(service.receivedSource, oldSource);
    });

    testWidgets('Missing metadata and ZIP permits only selected loose PDF roots', (tester) async {
      final service = _BackupService()..snapshot = null..archivesAvailable = false;
      allowed = true;
      await showAndroid(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
      expect(dialogText('Recovery completed'), findsOneWidget);
      expect(service.scannedFolder, oldSource['libraryUri']);
      expect(service.scannedDocuments, oldSource['documentsUri']);
      expect(service.scans, 1);
      expect(service.archiveRestores, 0);
      await tap(tester, find.text('Done'));
    });

    for (final recover in [false, true]) {
      testWidgets('Failed snapshot fallback asks before rebuilding loose folders: $recover', (tester) async {
        final service = _BackupService()..failSnapshot = true..archivesAvailable = false;
        allowed = true;
        await showAndroid(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
        await tap(tester, dialogText('Restore'));
        expect(find.text('Recover folders and PDFs instead?'), findsOneWidget);
        await tap(tester, find.text(recover ? 'Recover folders and PDFs' : 'Cancel'));
        expect(service.snapshotRestores, 1);
        expect(service.scans, recover ? 1 : 0);
        if (recover) {
          expect(service.scannedFolder, oldSource['libraryUri']);
          expect(service.scannedDocuments, oldSource['documentsUri']);
          expect(dialogText('Recovery completed'), findsOneWidget);
          await tap(tester, find.text('Done'));
        }
      });
    }

    testWidgets('Failed snapshot tries available ZIP before any loose PDF scan', (tester) async {
      final service = _BackupService()..failSnapshot = true;
      allowed = true;
      await showAndroid(tester, service, quickAction: 'restore_selected_portable', source: oldSource);
      await tap(tester, dialogText('Restore'));
      expect(find.text('Apply restore'), findsOneWidget);
      await tap(tester, find.text('Apply restore'));
      expect(find.text('Restore latest backup?'), findsOneWidget);
      await tap(tester, dialogText('Restore'));
      expect(dialogText('Recovery completed'), findsOneWidget);
      expect(service.archiveRestores, 1);
      expect(service.scans, 0);
      expect(service.receivedSource, oldSource);
      await tap(tester, find.text('Done'));
    });

    for (final selected in [false, true]) {
      testWidgets('PDF folder picker scans only selected root and reports failures: $selected', (tester) async {
        final service = _BackupService();
        if (selected) {
          pickedPdfs = external;
          service.scanResult['failed'] = 1;
        }
        await showAndroid(tester, service, quickAction: 'recover_selected_pdfs');
        expect(count('choosePdfRecoveryFolder'), 1);
        expect(service.scans, selected ? 1 : 0);
        if (selected) {
          expect(service.scannedFolder, external);
          expect(service.scannedDocuments, isNull);
          expect(dialogText('Recovery partially completed'), findsOneWidget);
          await tap(tester, find.text('Done'));
        }
      });
    }

    for (final selected in [false, true]) {
      testWidgets('Export to a folder preserves original archive after selection or cancellation: $selected', (tester) async {
        final service = _BackupService();
        pickedExport = selected ? external : null;
        await showAndroid(tester, service);
        await tap(tester, find.text('Export'));
        await tap(tester, find.text('A001'));
        await tap(tester, find.text('Continue'));
        await tap(tester, find.text('Save to folder'));
        expect(service.exported, selected ? ['A001:$external'] : <String>[]);
        expect(service.deleted, isEmpty);
        expect(service.archives, hasLength(2));
        if (selected) {
          expect(find.textContaining('The original backup remains unchanged.'), findsOneWidget);
        }
      });
    }

    testWidgets('Apple Files recovery protection explicitly connects and disconnects without deleting ZIPs', (tester) async {
      final service = _BackupService();
      await showIos(tester, service);
      expect(find.textContaining('Not configured.'), findsOneWidget);
      await tap(tester, find.text('Choose Recovery Folder'));
      expect(find.textContaining('Destination: Recovery Files'), findsOneWidget);
      expect(find.textContaining('Not yet copied'), findsOneWidget);
      expect(service.publishCalls, 0);
      await tap(tester, find.text('Disconnect'));
      expect(find.textContaining('Existing external ZIP files were not deleted.'), findsOneWidget);
      expect(find.textContaining('Not configured.'), findsOneWidget);
      expect(service.deleted, isEmpty);
    });

    testWidgets('Apple Files displays verified dates only for the matching granted destination', (tester) async {
      SharedPreferences.setMockInitialValues({
        'docsgrid_ios_external_full_destination': external,
        'docsgrid_ios_external_full_verified_at': '2026-01-01T00:00:00Z',
        'docsgrid_ios_external_database_destination': 'content://different/location',
        'docsgrid_ios_external_database_verified_at': '2026-01-01T00:00:00Z',
      });
      iosFolder = external;
      final service = _BackupService();
      await showIos(tester, service);
      expect(find.textContaining('Verified Full ZIP: 2026-01-01'), findsOneWidget);
      expect(find.textContaining('Verified Database ZIP: Not yet copied'), findsOneWidget);
      externalError = true;
      await resume(tester);
      expect(find.text('Recovery folder unavailable. Reconnect it in Files.'), findsOneWidget);
      expect(service.deleted, isEmpty);
    });

    for (final outcome in ['verified', 'local', 'failed']) {
      testWidgets('Apple Files full backup accurately reports external publication outcome: $outcome', (tester) async {
        final service = _BackupService()
          ..published = outcome == 'verified'
          ..failPublication = outcome == 'failed';
        iosFolder = external;
        await showIos(tester, service);
        await tap(tester, find.text('Create Backup'));
        await tap(tester, dialogText('Create Backup'));
        expect(find.text('Backup Successful'), findsOneWidget);
        expect(find.textContaining(outcome == 'verified'
            ? 'An external copy passed checksum verification.'
            : outcome == 'local' ? 'Local ZIP only.' : 'External copy failed.'), findsOneWidget);
        expect(service.publishCalls, 1);
        expect(service.fullCreates, 1);
        expect(service.deleted, isEmpty);
        await tap(tester, find.text('Done'));
      });
    }
  });

}
