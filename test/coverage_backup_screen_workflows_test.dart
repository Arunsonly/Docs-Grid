import 'dart:io';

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
    if (failRestore) throw StateError('Fixture restore failed');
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
  }) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DocumentToolsScreen(
      service: service, forceAndroidBackupForTesting: true,
      quickAction: quickAction, initialRecoverySource: source,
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

}
