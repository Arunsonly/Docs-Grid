import 'dart:io';

import 'package:docs_grid/features/tools/backup_chain.dart';
import 'package:docs_grid/features/tools/document_tools_screen.dart';
import 'package:docs_grid/features/tools/document_tools_service.dart';
import 'package:flutter/material.dart';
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
    onStage?.call('Checking PDFs');
    onProgress?.call(0, 0);
    onProgress?.call(1, 3);
    onProgress?.call(3, 3);
    return _Archive();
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

  Future<void> open(WidgetTester tester, _BackupService service) async {
    tester.view.physicalSize = const Size(800, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: DocumentToolsScreen(
      service: service, forceAndroidBackupForTesting: true,
    ))));
    await tester.pumpAndSettle();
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
}
