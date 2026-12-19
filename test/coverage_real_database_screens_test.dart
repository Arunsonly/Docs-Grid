import 'dart:async';
import 'package:docs_grid/core/storage/grid_storage_boundary.dart';
import 'package:docs_grid/features/documents/data/phone_index_cache.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_storage_summary.dart';
import 'package:docs_grid/features/documents/presentation/recycle_bin_dialog.dart';
import 'package:docs_grid/features/documents/presentation/document_expiry_screen.dart';
import 'package:docs_grid/features/documents/presentation/upcoming_expiry_card.dart';
import 'dart:io';
import 'package:docs_grid/features/categories/presentation/categories_screen.dart';
import 'package:docs_grid/core/security/app_lock.dart';
import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:docs_grid/features/reminders/data/reminder_notifications.dart';
import 'package:docs_grid/main.dart';
import 'package:docs_grid/features/about/app_tour.dart';
import 'dart:convert';
import 'support/audit_file_picker.dart';

import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/core/database/document_defaults.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/documents/data/document_profile_repository.dart';
import 'package:docs_grid/features/documents/presentation/document_profile_screen.dart';
import 'package:docs_grid/features/folders/presentation/folders_screen.dart';
import 'package:docs_grid/core/storage/storage_information_screen.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/documents/presentation/quick_access_card.dart';
import 'package:docs_grid/features/documents/presentation/profile_document_picker.dart';
import 'package:docs_grid/features/documents/presentation/documents_screen.dart';
import 'package:docs_grid/features/documents/data/home_organization_repository.dart';
import 'package:docs_grid/features/documents/presentation/organization_browser_screen.dart';
import 'package:docs_grid/features/documents/data/phone_recent_history.dart';
import 'package:docs_grid/features/documents/data/phone_star_repository.dart';
import 'package:docs_grid/features/documents/presentation/home_customisation_screen.dart';
import 'package:docs_grid/features/documents/presentation/smart_collections_screen.dart';
import 'package:docs_grid/features/history/presentation/history_screen.dart';
import 'package:docs_grid/features/reminders/presentation/reminders_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';


class _DelayedPhonePermission extends StorageLocationService {
  _DelayedPhonePermission() : super.forTesting(TargetPlatform.android);
  final permission = Completer<bool>();

  @override
  Future<GridStorageBoundary> gridStorageBoundary() async => GridStorageBoundary();

  @override
  Future<bool> hasAllFilesAccess() => permission.future;

  @override
  Future<List<Map<String, String>>> accessibleStorageRoots() async => [];
}

class _AuditOrganizationRepository extends HomeOrganizationRepository {
  bool failGroups = false;
  bool failPage = false;
  bool failNext = false;

  @override
  Future<List<OrganizationGroup>> groups(OrganizationSection section) async {
    if (failGroups) throw StateError('Fixture category read failure');
    return super.groups(section);
  }

  @override
  Future<List<OrganizationPreview>> page(OrganizationSection section,
      OrganizationGroup group, {OrganizationPreview? after, String search = '',
      int limit = 60}) async {
    if (failPage || (failNext && after != null)) {
      throw StateError('Fixture PDF page read failure');
    }
    return super.page(section, group, after: after, search: search, limit: limit);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Database db;
  const stamp = '2026-01-01T00:00:00.000Z';
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const storageChanges = MethodChannel('docsgrid/storage_changes');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() async {
    sqfliteFfiInit();
    // The library's supported widget-test factory keeps SQLite calls in the
    // test isolate; exercise production schema and repositories, not mock SQL.
    databaseFactory = databaseFactoryFfiNoIsolate;
    root = await Directory.systemTemp.createTemp('docsgrid_coverage_ui_');
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getApplicationDocumentsDirectory' ||
          call.method == 'getTemporaryDirectory' ||
          call.method == 'getApplicationSupportDirectory') {
        return root.path;
      }
      throw MissingPluginException(call.method);
    });
    db = await AppDatabase.instance.database;
  });

  tearDownAll(() async {
    await db.close();
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(storageChanges, null);
    await root.delete(recursive: true);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    // The host widget runner does not register Android's EventChannel.
    // Keep the real Dart listener and acknowledge only native subscription calls.
    messenger.setMockMethodCallHandler(storageChanges, (call) async {
      if (call.method == 'listen' || call.method == 'cancel') return null;
      throw MissingPluginException(call.method);
    });
    for (final table in ['history', 'reminders', 'document_tags', 'smart_collections', 'documents']) {
      await db.delete(table);
    }
    await db.delete('settings', where: 'key IN (?, ?)',
        whereArgs: [DocumentDefaults.hiddenKey, QuickAccessRepository.settingsKey]);
    // This is an isolated test database. Remove child relationships before
    // deleting fixtures, preserving the production foreign-key constraints.
    await db.update('folders', {'parent_id': null});
    await db.delete('folders');
  });

  Future<void> insertPdf(String id, String name, {bool deleted = false}) async {
    await db.insert('documents', {'id': id, 'name': name,
      'storage_uri': '${root.path}/$id.pdf', 'size_bytes': 100,
      'created_at': stamp, 'updated_at': stamp, 'deleted_at': deleted ? stamp : null});
  }

  Future<void> open(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(800, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MaterialApp(home: screen));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  // A route transition can settle before an asynchronous SQLite write,
  // activity-log write and subsequent FutureBuilder refresh have completed.
  // Keep the original UI assertions, with a bounded wait for actual rendering.
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var attempt = 0; attempt < 50; attempt++) {
      if (finder.evaluate().length == 1) return;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(finder, findsOneWidget);
  }

  Future<void> disposeScreen(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  testWidgets('Home shows 5.25 GB before permission resolves and clears it on denial', (tester) async {
    final prefs = await SharedPreferences.getInstance();
    await PhoneIndexCache.saveSummary(prefs, 'file:///storage/emulated/0', '', true,
      const PhonePdfStorageSummary(knownBytes: 5637144576, pdfCount: 40, complete: true));
    final storage = _DelayedPhonePermission();
    final lock = AppLockController();
    await tester.pumpWidget(MaterialApp(home: AppLockGate(
      controller: lock,
      child: Scaffold(body: DocumentsScreen(
        phonePlatformForTesting: TargetPlatform.android,
        phoneStorageForTesting: storage,
        phoneChangesForTesting: const Stream<StorageChangeNotice>.empty(),
      )),
    )));
    await tester.pump();
    expect(find.text('Phone PDFs'), findsOneWidget);
    expect(find.text('5.25 GB'), findsOneWidget);
    expect(storage.permission.isCompleted, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('5.25 GB'), findsOneWidget);
    storage.permission.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('5.25 GB'), findsNothing);
    expect(find.text('Permission needed'), findsOneWidget);
    expect(prefs.containsKey(PhoneIndexCache.summaryKey), isFalse);
    await disposeScreen(tester);
    lock.dispose();
  });

  testWidgets('Activity screen labels real saved actions and clears only history after confirmation', (tester) async {
    await insertPdf('a', 'Policy');
    for (final (id, action) in [('1', 'reminder_created'), ('2', 'backup_restored'),
        ('3', 'moved_to_recycle_bin'), ('4', 'opened')]) {
      await db.insert('history', {'id': id, 'action': action,
        'document_id': 'a', 'details_json': '{}', 'created_at': stamp});
    }
    await open(tester, const HistoryScreen());
    expect(find.text('Reminder created'), findsOneWidget);
    expect(find.text('Backup restored'), findsOneWidget);
    expect(find.text('Moved to Recycle Bin'), findsOneWidget);
    expect(find.text('PDF opened'), findsNothing);
    await tap(tester, find.byTooltip('Clear history'));
    await tap(tester, find.text('Cancel'));
    expect(await db.query('history'), hasLength(4));
    await tap(tester, find.byTooltip('Clear history'));
    await tap(tester, find.descendant(of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Clear history')));
    await waitFor(tester, find.text('No activity yet'));
    expect(find.text('No activity yet'), findsOneWidget);
    expect(await db.query('history'), isEmpty);
    expect((await db.query('documents')).single['id'], 'a');
    await disposeScreen(tester);
  });

  testWidgets('Profile picker excludes current and recycled IDs and returns exact selected PDF', (tester) async {
    await insertPdf('current', 'Current policy');
    await insertPdf('target', 'Target policy');
    await insertPdf('other', 'Other invoice');
    await insertPdf('deleted', 'Target deleted', deleted: true);
    DocumentRecord? picked;
    await open(tester, Scaffold(body: Builder(builder: (context) => TextButton(
      onPressed: () async {
        picked = await ProfileDocumentPicker.show(context, excluded: {'current'});
      }, child: const Text('Choose'),
    ))));
    await tap(tester, find.text('Choose'));
    expect(find.text('Current policy.pdf'), findsNothing);
    expect(find.text('Target deleted.pdf'), findsNothing);
    expect(find.text('Target policy.pdf'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'unmatched');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('No matching Grid PDFs'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Target');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Other invoice.pdf'), findsNothing);
    await tap(tester, find.text('Target policy.pdf'));
    expect(picked?.id, 'target');
    expect(await db.query('documents'), hasLength(4));
    await disposeScreen(tester);
  });

  testWidgets('Smart collections hide and restore built-in group without deleting tagged PDFs', (tester) async {
    await insertPdf('important', 'Important policy');
    await insertPdf('other', 'Other invoice');
    await db.insert('document_tags', {'document_id': 'important',
      'tag_id': DocumentDefaults.tagId('Important')});
    await open(tester, const SmartCollectionsScreen());
    final important = find.ancestor(of: find.text('Important Documents'), matching: find.byType(ListTile));
    await tap(tester, find.descendant(of: important, matching: find.byTooltip('Hide collection')));
    expect(find.text('Important Documents'), findsNothing);
    await tap(tester, find.byTooltip('Show hidden collections'));
    expect(find.text('Important Documents'), findsOneWidget);
    await tap(tester, find.descendant(of: important, matching: find.byTooltip('Show collection')));
    await tap(tester, find.text('Important Documents'));
    expect(find.text('Important policy.pdf'), findsOneWidget);
    expect(find.text('Other invoice.pdf'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect((await db.query('documents')).length, 2);
    expect((await db.query('document_tags')).single['document_id'], 'important');
    await disposeScreen(tester);
  });

  testWidgets('Smart collection create, edit and delete affects only virtual collection metadata', (tester) async {
    await insertPdf('policy', 'Policy');
    await insertPdf('invoice', 'Invoice');
    await open(tester, const SmartCollectionsScreen());
    await tap(tester, find.text('New collection'));
    await tester.enterText(find.byType(TextField).at(0), 'My policies');
    await tester.enterText(find.byType(TextField).at(1), 'Policy');
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save collection'));
    final list = await db.query('smart_collections');
    expect(list.single['name'], 'My policies');
    expect(list.single['query_text'], 'Policy');
    final title = find.text('My policies');
    await tester.scrollUntilVisible(title, 160);
    await tap(tester, title);
    expect(find.text('Policy.pdf'), findsOneWidget);
    expect(find.text('Invoice.pdf'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(title, 160);
    final tile = find.ancestor(of: title, matching: find.byType(ListTile));
    await tap(tester, find.descendant(of: tile, matching: find.byType(PopupMenuButton<String>)));
    await tap(tester, find.text('Edit'));
    await tester.enterText(find.byType(TextField).at(0), 'Renamed collection');
    await tap(tester, find.text('Save changes'));
    final renamed = (await db.query('smart_collections')).single;
    expect(renamed['id'], list.single['id']);
    expect(renamed['name'], 'Renamed collection');
    final newTitle = find.text('Renamed collection');
    await tester.scrollUntilVisible(newTitle, 160);
    final renamedTile = find.ancestor(of: newTitle, matching: find.byType(ListTile));
    await tap(tester, find.descendant(of: renamedTile, matching: find.byType(PopupMenuButton<String>)));
    await tap(tester, find.text('Delete'));
    await tap(tester, find.text('Cancel'));
    expect(await db.query('smart_collections'), hasLength(1));
    await tap(tester, find.descendant(of: renamedTile, matching: find.byType(PopupMenuButton<String>)));
    await tap(tester, find.text('Delete'));
    await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
    expect(await db.query('smart_collections'), isEmpty);
    expect((await db.query('documents')).map((r) => r['id']).toSet(), {'policy', 'invoice'});
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Reminder screen changes saved state without deleting linked PDF', (tester) async {
    await insertPdf('policy', 'Policy');
    final when = DateTime.now().add(const Duration(days: 10)).toUtc().toIso8601String();
    await db.insert('reminders', {'id': 'r', 'document_id': 'policy', 'title': 'Renew policy',
      'note': 'Check terms', 'remind_at_utc': when, 'timezone_id': 'UTC',
      'recurrence_rule': 'weekly', 'enabled': 1, 'status': 'scheduled',
      'next_fire_at_utc': when, 'created_at': stamp, 'updated_at': stamp});
    await open(tester, const RemindersScreen());
    expect(find.text('Renew policy'), findsOneWidget);
    expect(find.textContaining('Repeats weekly'), findsOneWidget);
    Future<void> action(String text) async {
      await tap(tester, find.byType(PopupMenuButton<String>));
      await tap(tester, find.text(text));
    }
    await action('Disable');
    expect((await db.query('reminders')).single['enabled'], 0);
    expect(tester.takeException(), isNull);
    await action('Mark completed');
    expect((await db.query('reminders')).single['status'], 'completed');
    await waitFor(tester, find.textContaining('Completed'));
    expect(find.textContaining('Completed'), findsOneWidget);
    await action('Delete');
    await tap(tester, find.text('Cancel'));
    expect(await db.query('reminders'), hasLength(1));
    await action('Delete');
    await tap(tester, find.widgetWithText(FilledButton, 'Delete'));
    expect(await db.query('reminders'), isEmpty);
    await waitFor(tester, find.textContaining('No reminders yet'));
    expect(find.textContaining('No reminders yet'), findsOneWidget);
    expect((await db.query('documents')).single['id'], 'policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid search and view switch preserve original document identity', (tester) async {
    await insertPdf('recent', 'Recent policy');
    await insertPdf('never', 'Never opened');
    await insertPdf('trashed', 'Deleted policy', deleted: true);
    await db.update('documents', {'last_opened_at': stamp},
        where: 'id IN (?, ?)', whereArgs: ['recent', 'trashed']);
    await open(tester, const Scaffold(body: DocumentsScreen(recentOnly: true)));
    expect(find.text('Recent policy.pdf'), findsOneWidget);
    expect(find.text('Never opened.pdf'), findsNothing);
    expect(find.text('Deleted policy.pdf'), findsNothing);
    await tap(tester, find.byTooltip('Switch to grid view'));
    expect(find.byTooltip('Switch to list view'), findsOneWidget);
    expect(find.byKey(const ValueKey('recent')), findsOneWidget);
    await tap(tester, find.byTooltip('Switch to list view'));
    await tester.enterText(find.byKey(const ValueKey('tour-home-search')), 'unmatched');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.text('Recent policy.pdf'), findsNothing);
    await tester.enterText(find.byKey(const ValueKey('tour-home-search')), 'Recent');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('recent')), findsOneWidget);
    expect((await db.query('documents')).length, 3);
    await disposeScreen(tester);
  });

  testWidgets('Removing a saved star changes only favorite metadata, not the PDF row', (tester) async {
    await insertPdf('star', 'Saved policy');
    await insertPdf('other', 'Other policy');
    await db.update('documents', {'is_favorite': 1}, where: 'id = ?', whereArgs: ['star']);
    await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
    expect(find.text('Saved policy.pdf'), findsOneWidget);
    expect(find.text('Other policy.pdf'), findsNothing);
    await tap(tester, find.byTooltip('Actions for Saved policy'));
    await tap(tester, find.text('Remove from Star'));
    expect(find.text('Saved policy.pdf'), findsNothing);
    final row = (await db.query('documents', where: 'id = ?', whereArgs: ['star'])).single;
    expect(row['is_favorite'], 0);
    expect(row['deleted_at'], isNull);
    expect(row['storage_uri'], '${root.path}/star.pdf');
    expect((await db.query('documents')).length, 2);
    await disposeScreen(tester);
  });


  testWidgets('Quick Access add, persist order and remove shortcuts without deleting folders', (tester) async {
    for (final (id, name) in [('coverage-folder-a', 'Coverage Alpha'), ('coverage-folder-b', 'Coverage Beta')]) {
      await db.insert('folders', {'id': id, 'name': name, 'created_at': stamp, 'updated_at': stamp});
    }
    final repo = QuickAccessRepository();
    final opened = <String>[];
    await open(tester, Scaffold(body: QuickAccessCard(onOpen: (pin) async {
      opened.add(pin.id);
    })));
    await tap(tester, find.text('Add'));
    await waitFor(tester, find.text('Coverage Alpha'));
    await tester.enterText(find.byType(TextField), 'Coverage Beta');
    await tester.pumpAndSettle();
    expect(find.text('Coverage Alpha'), findsNothing);
    final beta = find.widgetWithText(ListTile, 'Coverage Beta');
    await tap(tester, beta);
    await waitFor(tester, find.descendant(of: beta, matching: find.byIcon(Icons.check_circle_outline)));
    expect((await repo.list()).single.id, 'coverage-folder-b');
    await tester.enterText(find.byType(TextField), 'Coverage Alpha');
    await tester.pumpAndSettle();
    final alpha = find.widgetWithText(ListTile, 'Coverage Alpha');
    await tap(tester, alpha);
    await waitFor(tester, find.descendant(of: alpha, matching: find.byIcon(Icons.check_circle_outline)));
    expect((await repo.list()).map((p) => p.id), ['coverage-folder-b', 'coverage-folder-a']);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('Coverage Alpha'));
    await tap(tester, find.text('Coverage Alpha'));
    expect(opened, ['coverage-folder-a']);
    await tap(tester, find.byTooltip('Quick Access options'));
    await tap(tester, find.text('Edit'));
    tester.widget<ReorderableListView>(find.byType(ReorderableListView)).onReorderItem!(1, 0);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Save order'));
    await waitFor(tester, find.text('Quick Access'));
    expect((await repo.list()).map((p) => p.id), ['coverage-folder-a', 'coverage-folder-b']);
    await tap(tester, find.byTooltip('Quick Access options'));
    await tap(tester, find.text('Edit'));
    final tile = find.byKey(const ValueKey('folder:coverage-folder-b'));
    await tap(tester, find.descendant(of: tile, matching: find.byTooltip('Remove shortcut')));
    expect((await repo.list()).single.id, 'coverage-folder-a');
    await tap(tester, find.text('Save order'));
    await waitFor(tester, find.text('Quick Access'));
    expect((await db.query('folders', where: 'id IN (?, ?)',
        whereArgs: ['coverage-folder-a', 'coverage-folder-b'])), hasLength(2));
    await disposeScreen(tester);
  });

  testWidgets('Manual smart collection retains selected identity and excludes future matching PDFs', (tester) async {
    await insertPdf('one', 'Policy one');
    await insertPdf('two', 'Policy two');
    await insertPdf('other', 'Invoice');
    await open(tester, const SmartCollectionsScreen());
    await tap(tester, find.text('New collection'));
    await tester.enterText(find.byType(TextField).at(0), 'Manual policies');
    await tester.enterText(find.byType(TextField).at(1), 'Policy');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Choose PDFs'));
    await waitFor(tester, find.text('Choose Grid PDFs'));
    expect(find.text('Policy one.pdf'), findsOneWidget);
    expect(find.text('Policy two.pdf'), findsOneWidget);
    expect(find.text('Invoice.pdf'), findsNothing);
    await tap(tester, find.widgetWithText(SwitchListTile, 'Include future matching PDFs'));
    await tap(tester, find.widgetWithText(CheckboxListTile, 'Policy two.pdf'));
    await tap(tester, find.text('Done'));
    await tap(tester, find.text('Save collection'));
    await tester.scrollUntilVisible(find.text('Manual policies'), 160);
    final saved = (await db.query('smart_collections')).single;
    expect(saved['selection_mode'], 'manual_v2');
    expect(saved['included_ids_json'], '["one"]');
    await insertPdf('future', 'Policy future');
    await tester.scrollUntilVisible(find.text('Manual policies'), 160);
    await tap(tester, find.text('Manual policies'));
    expect(find.text('Policy one.pdf'), findsOneWidget);
    expect(find.text('Policy two.pdf'), findsNothing);
    expect(find.text('Policy future.pdf'), findsNothing);
    expect(await db.query('documents'), hasLength(4));
    await disposeScreen(tester);
  });


  Future<void> openHome(WidgetTester tester) async {
    for (final key in HomeSections.keys) {
      await HomeSections.setVisible(key, false);
    }
    await open(tester, const Scaffold(body: DocumentsScreen()));
    await waitFor(tester, find.byKey(const ValueKey('tour-recent')));
  }

  Future<void> searchGrid(WidgetTester tester, String query) async {
    await tester.enterText(find.byKey(const ValueKey('tour-home-search')), query);
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('home-search-grid-tab')));
  }

  Future<void> documentAction(WidgetTester tester, String name, String action) async {
    await tap(tester, find.byTooltip('Actions for $name'));
    await tap(tester, find.text(action));
  }

  testWidgets('Home search switches sources and clears selection without mutating library', (tester) async {
    await insertPdf('home-policy', 'Home policy');
    await insertPdf('home-other', 'Invoice');
    await openHome(tester);
    await waitFor(tester, find.text('2 Grid PDFs'));
    await searchGrid(tester, 'Home policy');
    final row = find.byKey(const ValueKey('home-policy'));
    await waitFor(tester, row);
    expect(find.byKey(const ValueKey('home-other')), findsNothing);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('home-search-phone-tab')));
    expect(find.text('1 selected'), findsNothing);
    expect(find.text('No matching PDFs in the scanned Phone Storage locations.'), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('home-search-grid-tab')));
    expect(row, findsOneWidget);
    await tap(tester, find.byTooltip('Clear search'));
    await waitFor(tester, find.byKey(const ValueKey('tour-recent')));
    expect(await db.query('documents'), hasLength(2));
    expect((await db.query('documents')).every((r) => r['deleted_at'] == null), isTrue);
    await disposeScreen(tester);
  });

  testWidgets('Home Grid search Select all includes every matching page and cancels bulk delete safely', (tester) async {
    final batch = db.batch();
    for (var i = 0; i < 105; i++) {
      batch.insert('documents', {'id': 'page-$i', 'name': 'Batch ${i.toString().padLeft(3, '0')}',
        'size_bytes': 100, 'created_at': stamp, 'updated_at': stamp});
    }
    await batch.commit(noResult: true);
    await insertPdf('outside', 'Unrelated');
    await openHome(tester);
    await searchGrid(tester, 'Batch');
    await waitFor(tester, find.byKey(const ValueKey('page-0')));
    await tester.longPress(find.byKey(const ValueKey('page-0')));
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('Select all'));
    await waitFor(tester, find.text('105 selected'));
    await tap(tester, find.byTooltip('Move selected to Recycle Bin'));
    await waitFor(tester, find.text('Move 105 files to recycle bin?'));
    await tap(tester, find.text('Cancel'));
    expect(find.text('105 selected'), findsOneWidget);
    expect(await db.query('documents', where: 'deleted_at IS NOT NULL'), isEmpty);
    await tap(tester, find.byTooltip('Clear all selection'));
    expect(find.text('105 selected'), findsNothing);
    expect(await db.query('documents'), hasLength(106));
    await disposeScreen(tester);
  });

  testWidgets('Home Grid bulk trash changes only selected metadata and retains original PDF bytes', (tester) async {
    await insertPdf('chosen-a', 'Chosen Alpha');
    await insertPdf('chosen-b', 'Chosen Beta');
    await insertPdf('unrelated', 'Unrelated');
    final files = <File>[];
    for (final id in ['chosen-a', 'chosen-b', 'unrelated']) {
      final f = File('${root.path}/$id.pdf');
      f.writeAsStringSync('%PDF-1.4\n$id\n%%EOF');
      files.add(f);
    }
    final before = files.map((f) => f.readAsBytesSync()).toList();
    await openHome(tester);
    await searchGrid(tester, 'Chosen');
    await waitFor(tester, find.byKey(const ValueKey('chosen-a')));
    await tester.longPress(find.byKey(const ValueKey('chosen-a')));
    await tester.pumpAndSettle();
    await tap(tester, find.byTooltip('Select all'));
    await waitFor(tester, find.text('2 selected'));
    await tap(tester, find.byTooltip('Move selected to Recycle Bin'));
    await tap(tester, find.text('Move to recycle bin'));
    await waitFor(tester, find.text('No matching PDFs in Grid Storage.'));
    expect((await db.query('documents', where: 'deleted_at IS NOT NULL')).map((r) => r['id']).toSet(),
        {'chosen-a', 'chosen-b'});
    expect((await db.query('documents', where: 'deleted_at IS NULL')).single['id'], 'unrelated');
    expect(files.map((f) => f.readAsBytesSync()).toList(), before);
    await disposeScreen(tester);
    for (final f in files) {
      f.deleteSync();
    }
  });

  testWidgets('Grid document category and tag menus persist assignments and preserve identity', (tester) async {
    await insertPdf('labelled', 'Labelled policy');
    await db.update('documents', {'is_favorite': 1}, where: 'id = ?', whereArgs: ['labelled']);
    await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
    await documentAction(tester, 'Labelled policy', 'Set category');
    await waitFor(tester, find.text('Choose category'));
    final insurance = find.widgetWithText(ListTile, 'Insurance');
    await tester.scrollUntilVisible(insurance, 150, scrollable: find.descendant(
        of: find.byType(BottomSheet), matching: find.byType(Scrollable)));
    await tap(tester, insurance);
    expect((await db.query('documents')).single['category_id'], 'insurance');
    await documentAction(tester, 'Labelled policy', 'Edit tags');
    await waitFor(tester, find.text('Document tags'));
    final important = find.widgetWithText(CheckboxListTile, 'Important');
    await tester.scrollUntilVisible(important, 120, scrollable: find.descendant(
        of: find.byType(BottomSheet), matching: find.byType(Scrollable)));
    await tap(tester, important);
    await tap(tester, find.text('Save tags'));
    expect((await db.query('document_tags')).single['tag_id'], DocumentDefaults.tagId('Important'));
    await documentAction(tester, 'Labelled policy', 'Set category');
    await tap(tester, find.text('No category'));
    expect((await db.query('documents')).single['category_id'], isNull);
    expect((await db.query('documents')).single['id'], 'labelled');
    expect((await db.query('documents')).single['is_favorite'], 1);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent live update, star and clear keep Grid and Phone identities independent', (tester) async {
    await insertPdf('grid-policy', 'Grid policy');
    const uri = 'content://fixture/phone-policy';
    await PhoneRecentHistory.recordOpened(uri, 'Phone policy.pdf', folderPath: 'Download', sizeBytes: 100);
    await openHome(tester);
    final recent = find.byKey(const ValueKey('tour-recent'));
    await tap(tester, find.descendant(of: recent, matching: find.text('Phone')));
    await waitFor(tester, find.byKey(const ValueKey('phone-recent-$uri')));
    await documentAction(tester, 'Phone policy.pdf', 'Add to Star');
    expect((await PhoneStarRepository.list()).single['uri'], uri);
    await tap(tester, find.byTooltip('Recent options'));
    await tap(tester, find.text('Starred'));
    await waitFor(tester, find.byKey(const ValueKey('phone-starred-$uri')));
    await tap(tester, find.byTooltip('Starred options'));
    await tap(tester, find.text('Recent'));
    const second = 'content://fixture/newly-opened';
    await PhoneRecentHistory.recordOpened(second, 'Newly opened.pdf', sizeBytes: 200);
    await waitFor(tester, find.byKey(const ValueKey('phone-recent-$second')));
    await tap(tester, find.byTooltip('Recent options'));
    await tap(tester, find.text('Clear Recent'));
    await waitFor(tester, find.text('No recent Phone PDFs'));
    await tap(tester, find.descendant(of: recent, matching: find.text('Grid')));
    await waitFor(tester, find.text('No recent Grid PDFs'));
    expect((await PhoneStarRepository.list()).single['uri'], uri);
    expect((await db.query('documents')).single['id'], 'grid-policy');
    expect((await db.query('documents')).single['deleted_at'], isNull);
    await disposeScreen(tester);
  });

  testWidgets('Recent selection supports selecting all, cancellation and safe return to Home', (tester) async {
    await insertPdf('recent-a', 'Recent Alpha');
    await insertPdf('recent-b', 'Recent Beta');
    await openHome(tester);
    final row = find.byKey(const ValueKey('recent-recent-a'));
    await waitFor(tester, row);
    await tester.ensureVisible(row);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Select all'));
    expect(find.text('2 selected'), findsOneWidget);
    await tap(tester, find.text('Delete'));
    // The selection screen retains its busy state while the dialog is open.
    await waitFor(tester, find.text('Move 2 files to recycle bin?'));
    await tap(tester, find.text('Cancel'));
    expect(find.text('2 selected'), findsOneWidget);
    await tap(tester, find.text('Select all'));
    expect(find.text('2 selected'), findsNothing);
    await tap(tester, find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.arrow_back)));
    await waitFor(tester, find.byKey(const ValueKey('tour-recent')));
    expect(await db.query('documents', where: 'deleted_at IS NOT NULL'), isEmpty);
    expect(await db.query('documents'), hasLength(2));
    await disposeScreen(tester);
  });


  testWidgets('Grid open dispatch updates Recent only after native success', (tester) async {
    await insertPdf('open-ok', 'Open policy');
    await db.update('documents', {'is_favorite': 1}, where: 'id = ?', whereArgs: ['open-ok']);
    const storage = MethodChannel('docsgrid/storage');
    var accepted = false;
    final opened = <String>[];
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'openPdf') {
        opened.add((call.arguments as Map)['uri'] as String);
        return accepted;
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
    await tap(tester, find.byKey(const ValueKey('open-ok')));
    await waitFor(tester, find.textContaining('Could not open PDF'));
    expect((await db.query('documents')).single['last_opened_at'], isNull);
    accepted = true;
    await tap(tester, find.byKey(const ValueKey('open-ok')));
    expect((await db.query('documents')).single['last_opened_at'], isNotNull);
    expect(opened, List.filled(2, Uri.file('${root.path}/open-ok.pdf').toString()));
    expect((await db.query('documents')).single['id'], 'open-ok');
    await disposeScreen(tester);
  });

  testWidgets('Grid single trash confirmation retains physical bytes and cancelled records', (tester) async {
    await insertPdf('trash-single', 'Keep until confirmed');
    final f = File('${root.path}/trash-single.pdf')..writeAsStringSync('%PDF-1.4 fixture');
    addTearDown(() { if (f.existsSync()) f.deleteSync(); });
    await db.update('documents', {'is_favorite': 1}, where: 'id = ?', whereArgs: ['trash-single']);
    await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
    await documentAction(tester, 'Keep until confirmed', 'Move to Recycle Bin');
    expect(find.text('Move to Recycle Bin?'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect((await db.query('documents')).single['deleted_at'], isNull);
    await documentAction(tester, 'Keep until confirmed', 'Move to Recycle Bin');
    await tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move')));
    // OS file-lock acquisition and durable journal finalization are asynchronous.
    // Wait for the actual removal from the rendered list, not just dialog dismissal.
    for (var attempt = 0; attempt < 100 &&
        find.byKey(const ValueKey('trash-single')).evaluate().isNotEmpty; attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect((await db.query('documents')).single['deleted_at'], isNotNull);
    expect(f.readAsStringSync(), '%PDF-1.4 fixture');
    expect(find.byKey(const ValueKey('trash-single')), findsNothing);
    await disposeScreen(tester);
  });

  testWidgets('Grid move cancellation does not change document location', (tester) async {
    await insertPdf('move-cancel', 'Move candidate');
    await db.update('documents', {'is_favorite': 1}, where: 'id = ?', whereArgs: ['move-cancel']);
    final before = (await db.query('documents')).single;
    await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
    await documentAction(tester, 'Move candidate', 'Move to folder');
    expect(find.text('Move PDF'), findsOneWidget);
    expect(find.text('Create folder'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect((await db.query('documents')).single, before);
    await disposeScreen(tester);
  });

  testWidgets('Home Recent switches horizontal views without changing PDF metadata', (tester) async {
    await insertPdf('horizontal-grid', 'Horizontal Grid');
    await db.update('documents', {'is_favorite': 1}, where: 'id = ?', whereArgs: ['horizontal-grid']);
    const uri = 'content://fixture/horizontal-phone';
    // This test concerns rendering existing shortcuts, not writing them.
    // Seed the persisted format directly: the repository's serialized Future
    // tail can belong to an earlier widget test's fake-async zone.
    final shortcut = {'uri': uri, 'name': 'Horizontal Phone.pdf',
      'referenceId': 'horizontal-ref', 'sizeBytes': 42};
    SharedPreferences.setMockInitialValues({
      PhoneRecentHistory.storageKey: [jsonEncode({...shortcut, 'openedAt': stamp})],
      PhoneStarRepository.storageKey: [jsonEncode({...shortcut, 'starredAt': stamp})],
    });
    await openHome(tester);
    await tap(tester, find.byTooltip('Switch to grid view'));
    await waitFor(tester, find.byKey(const ValueKey('recent-card-horizontal-grid')));
    final recent = find.byKey(const ValueKey('tour-recent'));
    await tap(tester, find.descendant(of: recent, matching: find.text('Phone')));
    await waitFor(tester, find.byKey(const ValueKey('phone-recent-card-$uri')));
    await tap(tester, find.byTooltip('Recent options'));
    await tap(tester, find.text('Starred'));
    await waitFor(tester, find.byKey(const ValueKey('phone-starred-card-$uri')));
    await tap(tester, find.descendant(of: recent, matching: find.text('Grid')));
    await waitFor(tester, find.byKey(const ValueKey('recent-card-horizontal-grid')));
    await tap(tester, find.byTooltip('Starred options'));
    await tap(tester, find.text('Refresh Starred'));
    expect((await db.query('documents')).single['is_favorite'], 1);
    final stars = await PhoneStarRepository.list();
    expect(stars.single['uri'], uri);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent details and file location display saved provider path without importing', (tester) async {
    const uri = 'content://fixture/location-policy';
    SharedPreferences.setMockInitialValues({
      PhoneRecentHistory.storageKey: [jsonEncode({'uri': uri,
        'name': 'Location policy.pdf', 'referenceId': 'location-ref',
        'folderPath': 'Download/Insurance', 'sizeBytes': 1024, 'openedAt': stamp})],
    });
    await openHome(tester);
    final recent = find.byKey(const ValueKey('tour-recent'));
    await tap(tester, find.descendant(of: recent, matching: find.text('Phone')));
    await waitFor(tester, find.byKey(const ValueKey('phone-recent-$uri')));
    await documentAction(tester, 'Location policy.pdf', 'File Location');
    expect(find.text('File Location'), findsOneWidget);
    expect(find.text('Open folder'), findsOneWidget);
    await tap(tester, find.text('Close'));
    await documentAction(tester, 'Location policy.pdf', 'Details');
    expect(find.text('Full PDF name'), findsOneWidget);
    expect(find.text('File size'), findsOneWidget);
    await tap(tester, find.text('Close'));
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });


  Future<void> folderFixture(String id, String name, {String? parent}) async {
    await db.insert('folders', {'id': id, 'name': name, 'parent_id': parent,
      'created_at': stamp, 'updated_at': stamp});
  }

  Future<void> folderMenu(WidgetTester tester, String key, String action, {bool pdf = false}) async {
    await tap(tester, find.descendant(of: find.byKey(ValueKey(key)),
        matching: find.byTooltip(pdf ? 'PDF actions' : 'Folder actions')));
    await tap(tester, find.text(action));
  }



  Future<void> abcUnavailable(String table,Future<void> Function() during) async {
    await db.execute('ALTER TABLE $table RENAME TO abc_unavailable');
    try {await during();} finally {await db.execute('ALTER TABLE abc_unavailable RENAME TO $table');}
  }


  testWidgets('ABC bin checkboxes and close preserve both items',(t) async {
    await insertPdf('test','Test');
    final doc=await DocumentRepository().getById('test');
    var changes=0;
    await open(t,Scaffold(body:Builder(builder:(ctx)=>TextButton(onPressed:()=>showDialog<void>(context:ctx,
      builder:(_)=>RecycleBinDialog(folders:const [{'id':'x','name':'X'}],pdfs:[doc!],
        inspectFolder:(_) async => {},restoreFolder:(_) async {changes++;},deleteFolder:(_) async {changes++;},
        restorePdf:(_) async {changes++;},deletePdf:(_) async {changes++;},
        onChanged:({required bool pdfChanged}) async {changes++;})),child:const Text('Show')))));
    await tap(t,find.text('Show'));
    await t.longPress(find.byKey(const ValueKey('recycle-folder-x')));
    await t.pumpAndSettle();
    final box=find.byKey(const ValueKey('recycle-pdf-check-test'));
    await tap(t,box);
    await tap(t,find.byKey(const ValueKey('recycle-folder-check-x')));
    expect(t.widget<Checkbox>(box).value,true);
    final close=find.byKey(const ValueKey('recycle-close'));
    await tap(t,close);
    expect(box,findsNothing);
    await tap(t,close);
    expect(close,findsNothing);
    expect(changes,0);
    await disposeScreen(t);
  });

  testWidgets('ABC Smart Collection results retry after unavailable data',(t) async {
    await insertPdf('important','Important policy');
    await db.insert('document_tags',{'document_id':'important','tag_id':DocumentDefaults.tagId('Important')});
    await open(t,const SmartCollectionsScreen());
    final retry=find.text('Could not load PDFs. Retry');
    await abcUnavailable('documents',() async {
      await tap(t,find.text('Important Documents'));
      await waitFor(t,retry);
    });
    await tap(t,retry);
    await waitFor(t,find.text('Important policy.pdf'));
    await disposeScreen(t);
  });

  testWidgets('ABC Grid explicit paging includes document 61',(t) async {
    for(var i=0;i<61;i++){await insertPdf('abc$i','Item $i');}
    await open(t,const Scaffold(body:FoldersScreen()));
    t.view.physicalSize=const Size(800,15000);
    await t.pumpAndSettle();
    await waitFor(t,find.text('Load more PDFs'));
    await tap(t,find.text('Load more PDFs'));
    await t.pumpAndSettle();
    expect(find.text('Load more PDFs'),findsNothing);
    expect(find.byWidgetPredicate((w)=>w is Card && w.key.toString().contains('grid-pdf-')),findsNWidgets(61));
    await disposeScreen(t);
  });

  testWidgets('ABC storage refresh keeps the retry state for an offline provider',(t) async {
    await t.pumpWidget(const MaterialApp(home:StorageInformationScreen()));
    final retry=find.text('Could not read storage. Retry');
    await waitFor(t,retry);
    await t.tap(find.byTooltip('Refresh'));
    await t.pump();
    await waitFor(t,retry);
    expect(await db.query('documents'),isEmpty);
    await disposeScreen(t);
  });

  testWidgets('ABC Home customization can retry a malformed setting',(t) async {
    SharedPreferences.setMockInitialValues({HomeSections.prefix+HomeSections.keys.first:'bad'});
    await open(t,const HomeCustomisationScreen());
    await waitFor(t,find.text('Retry'));
    SharedPreferences.setMockInitialValues({});
    await tap(t,find.text('Retry'));
    expect(find.text('Retry'),findsNothing);
    expect(find.byType(SwitchListTile),findsWidgets);
    await disposeScreen(t);
  });

  testWidgets('ABC Home Grid selection checkbox and clear selection keep both IDs',(t) async {
    await insertPdf('first','Customer one');
    await insertPdf('second','Customer two');
    await openHome(t);
    await searchGrid(t,'Customer');
    final first=find.byKey(const ValueKey('first'));
    final second=find.byKey(const ValueKey('second'));
    await waitFor(t,first);
    await t.longPress(first);
    await t.pumpAndSettle();
    await tap(t,find.descendant(of:second,matching:find.byType(Checkbox)));
    expect(find.text('2 selected'),findsOneWidget);
    await tap(t,find.byTooltip('Clear selection'));
    expect(find.text('2 selected'),findsNothing);
    expect(await db.query('documents'),hasLength(2));
    await disposeScreen(t);
  });

  testWidgets('ABC favorites retry after document query failure',(t) async {
    await abcUnavailable('documents',() async {
      await open(t,const Scaffold(body:DocumentsScreen(favoritesOnly:true)));
      await waitFor(t,find.text('Try again'));
      expect(find.textContaining('SELECT COUNT'),findsNothing);
      expect(t.takeException(),isNull);
    });
    await tap(t,find.text('Try again'));
    await waitFor(t,find.text('No starred PDFs yet'));
    await disposeScreen(t);
  });

  testWidgets('ABC collection selection search reset and invalid tag recovery',(t) async {
    await insertPdf('one','Policy one');
    await insertPdf('two','Policy two');
    await open(t,const SmartCollectionsScreen());
    await tap(t,find.text('New collection'));
    await t.enterText(find.byType(TextField).first,'Policies');
    await tap(t,find.text('New tag'));
    await tap(t,find.text('Cancel').last);
    await tap(t,find.text('New tag'));
    await t.enterText(find.byType(TextField).last,'Important');
    await tap(t,find.text('Create tag'));
    await waitFor(t,find.text('Could not create tag'));
    await tap(t,find.text('OK'));
    await tap(t,find.text('Choose PDFs'));
    await waitFor(t,find.text('Choose Grid PDFs'));
    await t.enterText(find.byType(TextField).last,'one');
    await t.pumpAndSettle();
    expect(find.text('Policy two.pdf'),findsNothing);
    await tap(t,find.text('Clear shown'));
    expect(find.text('1 selected'),findsOneWidget);
    await tap(t,find.text('Select shown'));
    expect(find.text('2 selected'),findsOneWidget);
    await tap(t,find.text('Cancel').last);
    await tap(t,find.text('Choose PDFs'));
    await tap(t,find.text('Include future matching PDFs'));
    await tap(t,find.text('Done'));
    await tap(t,find.text('Reset to automatic matching'));
    expect(find.text('Reset to automatic matching'),findsNothing);
    await tap(t,find.text('Cancel'));
    expect(await db.query('smart_collections'),isEmpty);
    await disposeScreen(t);
  });
  testWidgets('ABC collection category change and query failure recover after restoring access',(t) async {
    await open(t,const SmartCollectionsScreen());
    await tap(t,find.text('New collection'));
    await tap(t,find.text('Any category').first);
    await tap(t,find.text('Insurance').last);
    await t.pump(const Duration(milliseconds:500));
    await t.pumpAndSettle();
    await abcUnavailable('documents',() async {
      await t.enterText(find.byType(TextField).at(1),'Policy');
      await t.pump(const Duration(milliseconds:500));
      await waitFor(t,find.text('Preview unavailable · Retry'));
      await tap(t,find.text('Choose PDFs'));
      await waitFor(t,find.text('Could not load Grid PDFs'));
      await tap(t,find.text('Close'));
    });
    await tap(t,find.text('Preview unavailable · Retry'));
    await t.pump(const Duration(milliseconds:500));
    await waitFor(t,find.text('0 PDFs in collection'));
    await disposeScreen(t);
  });

  testWidgets('ABC expiry retry and picker page two return real documents',(t) async {
    for(var i=0;i<61;i++){await insertPdf('pdf$i','Contract $i');}
    await abcUnavailable('documents',() async {
      await open(t,const DocumentExpiryScreen());
      await waitFor(t,find.text('Retry'));
    });
    await tap(t,find.text('Retry'));
    expect(find.text('Retry'),findsNothing);
    await open(t,const Scaffold(body:UpcomingExpiryCard()));
    await tap(t,find.text('Upcoming Expiry'));
    await waitFor(t,find.text('Document Expiry'));
    await abcUnavailable('documents',() async {
      await tap(t,find.text('Add document'));
      await waitFor(t,find.text('Retry'));
    });
    await tap(t,find.text('Retry'));
    await t.scrollUntilVisible(find.text('Load more'),700,scrollable:find.descendant(of:find.byType(ListView).last,matching:find.byType(Scrollable)).first);
    await tap(t,find.text('Load more'));
    expect(find.text('Load more'),findsNothing);
    expect(find.text('Select Grid PDF'),findsOneWidget);
    expect(await db.query('documents'),hasLength(61));
    await disposeScreen(t);
  });

  testWidgets('ABC activity list retry after a database read error',(t) async {
    final retry=find.text('Could not load activity. Try again.');
    await abcUnavailable('history',() async {
      await open(t,const HistoryScreen());
      await waitFor(t,retry);
    });
    await tap(t,retry);
    await waitFor(t,find.text('No activity yet'));
    await disposeScreen(t);
  });

  testWidgets('ABC Quick Access retries settings and folder loads then changes source',(t) async {
    await folderFixture('work','Work');
    final retry=find.text('Could not load shortcuts. Retry');
    await abcUnavailable('settings',() async {
      await open(t,Scaffold(body:QuickAccessCard(onOpen:(_) async {})));
      await waitFor(t,retry);
    });
    await tap(t,retry);
    await abcUnavailable('folders',() async {
      await tap(t,find.text('Add'));
      await waitFor(t,find.text('Retry'));
    });
    await tap(t,find.text('Retry'));
    await waitFor(t,find.text('Work'));
    await tap(t,find.text('folder').first);
    await tap(t,find.text('category').last);
    await waitFor(t,find.text('Insurance'));
    expect(find.text('Work'),findsNothing);
    expect(await QuickAccessRepository().list(),isEmpty);
    await disposeScreen(t);
  });

  testWidgets('ABC Grid name prompt cancels and batch folder move cancels before trash',(t) async {
    await open(t,const Scaffold(body:FoldersScreen()));
    await waitFor(t,find.text('Create folder'));
    await tap(t,find.text('Create folder'));
    await tap(t,find.text('Cancel'));
    expect(await db.query('folders'),isEmpty);
    await disposeScreen(t);
    await folderFixture('source','Source');
    await folderFixture('dest','Target');
    await open(t,const Scaffold(body:FoldersScreen()));
    final source=find.byKey(const ValueKey('folder-source'));
    await waitFor(t,source);
    await t.longPress(source);
    await t.pumpAndSettle();
    await tap(t,find.byKey(const ValueKey('grid-folder-move-selected')));
    await waitFor(t,find.text('Move selected folders to'));
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect((await db.query('folders',where:"id='source'")).single['parent_id'],isNull);
    if(find.byKey(const ValueKey('grid-folder-delete-selected')).evaluate().isEmpty){
      await t.longPress(source);await t.pumpAndSettle();
    }
    await tap(t,find.byKey(const ValueKey('grid-folder-delete-selected')));
    await tap(t,find.text('Move to Recycle Bin'));
    for(var i=0;i<70 && source.evaluate().isNotEmpty;i++){
      await t.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:20)));
      await t.pump(const Duration(milliseconds:60));
    }
    expect(source,findsNothing);
    await waitFor(t,find.byKey(const ValueKey('folder-dest')));
    expect((await db.query('folders',where:"id='source'")).single['deleted_at'],isNotNull);
    expect((await db.query('folders',where:"id='dest'")).single['deleted_at'],isNull);
    await disposeScreen(t);
  });

  testWidgets('ABC Grid location tags and calendar cancel; category and name persist',(t) async {
    await insertPdf('abc','Original');
    await db.update('documents',{'category_id':'insurance'});
    await open(t,const Scaffold(body:FoldersScreen()));
    Future<void> menu(String name) async {
      await waitFor(t,find.byKey(const ValueKey('grid-pdf-abc')));
      await folderMenu(t,'grid-pdf-abc',name,pdf:true);
    }
    await menu('File Location');
    await waitFor(t,find.text('Close'));
    await tap(t,find.text('Close'));
    await menu('Edit tags');
    await waitFor(t,find.text('Cancel'));
    await tap(t,find.text('Cancel'));
    await menu('Add to reminder');
    await waitFor(t,find.text('Date & time'));
    await tap(t,find.text('Date & time'));
    await tap(t,find.text('Cancel').last);
    await tap(t,find.text('Cancel'));
    expect(await db.query('reminders'),isEmpty);
    await menu('Set category');
    await waitFor(t,find.text('Uncategorised'));
    await tap(t,find.text('Uncategorised'));
    expect((await db.query('documents')).single['category_id'],isNull);
    File('${root.path}/abc.pdf').writeAsStringSync('%PDF-1.4 test');
    await menu('Rename');
    await t.enterText(find.byType(TextField).last,'Renamed');
    await tap(t,find.text('Save'));
    await waitFor(t,find.text('Renamed.pdf'));
    expect((await db.query('documents')).single['id'],'abc');
    await disposeScreen(t);
  });

  testWidgets('ABC unavailable Grid share keeps original record and warns user',(t) async {
    await insertPdf('missing','Absent');
    await open(t,const Scaffold(body:FoldersScreen()));
    final row=find.byKey(const ValueKey('grid-pdf-missing'));
    await waitFor(t,row);
    await t.longPress(row);
    await t.pumpAndSettle();
    await tap(t,find.byKey(const ValueKey('grid-pdf-share-selected')));
    await waitFor(t,find.textContaining('Could not share'));
    expect((await db.query('documents')).single['id'],'missing');
    await disposeScreen(t);
  });

  testWidgets('ABC Grid search filters both layouts and clearing restores all original IDs', (t) async {
    await insertPdf('abc-alpha','Alpha policy');
    await insertPdf('abc-beta','Beta policy');
    await open(t,const Scaffold(body:FoldersScreen()));
    final a=find.byKey(const ValueKey('grid-pdf-abc-alpha'));
    final b=find.byKey(const ValueKey('grid-pdf-abc-beta'));
    await waitFor(t,a);
    await waitFor(t,b);
    for(var j=0;j<2;j++){
      final toggle=find.byKey(const ValueKey('grid-view-mode-toggle'));
      final before=t.widget<IconButton>(toggle).tooltip;
      await t.enterText(find.byKey(const ValueKey('tour-grid-search')),'bEtA');
      await t.pumpAndSettle();
      await waitFor(t,b);
      expect(a,findsNothing);
      await tap(t,toggle);
      expect(t.widget<IconButton>(toggle).tooltip,isNot(before));
      await waitFor(t,b);
      expect(a,findsNothing);
      await tap(t,find.byTooltip('Clear search'));
      await waitFor(t,a);
      await waitFor(t,b);
    }
    expect((await db.query('documents')).map((r)=>r['id']),unorderedEquals(['abc-alpha','abc-beta']));
    await disposeScreen(t);
  });

  testWidgets('ABC Grid File Location opens the correct folder and highlights exactly one Card',(t) async {
    await insertPdf('x','Alpha');
    await insertPdf('y','Zulu');
    await open(t,const Scaffold(body:FoldersScreen()));
    await waitFor(t,find.byKey(const ValueKey('grid-pdf-y')));
    await folderMenu(t,'grid-pdf-y','File Location',pdf:true);
    await waitFor(t,find.text('Open folder'));
    await tap(t,find.text('Open folder'));
    final y=find.byKey(const ValueKey('grid-pdf-y'));
    final x=find.byKey(const ValueKey('grid-pdf-x'));
    await waitFor(t,y);
    await waitFor(t,x);
    expect(t.widget<Card>(y).color,Theme.of(t.element(y)).colorScheme.secondaryContainer);
    expect(t.widget<Card>(x).color,isNull);
    expect(y.hitTestable(),findsOneWidget);
    await disposeScreen(t);
  });


  for(final folders in [true,false]){
    testWidgets('ABC Grid checkboxes update count without modifying data folders=$folders',(t) async {
      for(final id in ['first','second']){
        if(folders){await folderFixture(id,id);}else{await insertPdf(id,id);}
      }
      await open(t,const Scaffold(body:FoldersScreen()));
      final prefix=folders?'folder-':'grid-pdf-';
      final first=find.byKey(ValueKey('${prefix}first'));
      final second=find.byKey(ValueKey('${prefix}second'));
      await waitFor(t,first);
      await t.longPress(first);
      await t.pumpAndSettle();
      final box=find.descendant(of:second,matching:find.byType(Checkbox));
      await tap(t,box);
      expect(find.text('2 selected'),findsOneWidget);
      await tap(t,box);
      expect(find.text('1 selected'),findsOneWidget);
      expect(await db.query(folders?'folders':'documents',where:'deleted_at IS NULL'),hasLength(2));
      await disposeScreen(t);
    });
  }

  testWidgets('Grid creates and renames a folder without replacing its identity', (tester) async {
    await folderFixture('original-folder', 'Original folder');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('folder-original-folder')));
    await folderMenu(tester, 'folder-original-folder', 'Rename');
    await tester.enterText(find.byType(TextFormField), 'Renamed folder');
    await tap(tester, find.text('Save'));
    await waitFor(tester, find.text('Renamed folder'));
    expect((await db.query('folders')).single['id'], 'original-folder');
    await tap(tester, find.byKey(const ValueKey('tour-grid-create-folder')));
    await tester.enterText(find.byType(TextFormField), 'Second folder');
    await tap(tester, find.text('Save'));
    await waitFor(tester, find.text('Second folder'));
    expect((await db.query('folders')).map((r) => r['name']).toSet(),
        {'Renamed folder', 'Second folder'});
    await disposeScreen(tester);
  });

  testWidgets('Grid folder bulk selection details include nested PDFs and cancel retains all data', (tester) async {
    await folderFixture('alpha', 'Alpha folder');
    await folderFixture('beta', 'Beta folder');
    await folderFixture('child', 'Child folder', parent: 'alpha');
    await insertPdf('nested-pdf', 'Nested policy');
    await db.update('documents', {'folder_id': 'child'}, where: 'id = ?', whereArgs: ['nested-pdf']);
    await open(tester, const Scaffold(body: FoldersScreen()));
    final alpha = find.byKey(const ValueKey('folder-alpha'));
    await waitFor(tester, alpha);
    await tester.longPress(alpha);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('grid-folder-select-all')));
    expect(find.text('2 selected'), findsOneWidget);
    await tap(tester, find.byKey(const ValueKey('grid-folder-selected-more')));
    await tap(tester, find.text('Details'));
    expect(find.text('Selected folders: 2'), findsOneWidget);
    expect(find.text('Folders inside: 1'), findsOneWidget);
    expect(find.text('PDFs inside: 1'), findsOneWidget);
    await tap(tester, find.text('Close'));
    await tap(tester, find.byKey(const ValueKey('grid-folder-delete-selected')));
    expect(find.text('Move folders to Recycle Bin?'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect(await db.query('folders', where: 'deleted_at IS NOT NULL'), isEmpty);
    expect(await db.query('documents', where: 'deleted_at IS NOT NULL'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Grid folder pin is a shortcut and not a duplicate folder', (tester) async {
    await folderFixture('pinned-folder', 'Pinned folder');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('folder-pinned-folder')));
    await folderMenu(tester, 'folder-pinned-folder', 'Pin to Quick Access');
    await waitFor(tester, find.text('Pinned to Quick Access'));
    final pins = await QuickAccessRepository().list();
    expect(pins.single.id, 'pinned-folder');
    expect((await db.query('folders')).single['id'], 'pinned-folder');
    await disposeScreen(tester);
  });

  testWidgets('Grid PDF selection reports aggregate bytes without modifying documents', (tester) async {
    await insertPdf('pdf-alpha', 'Alpha policy');
    await insertPdf('pdf-beta', 'Beta policy');
    await open(tester, const Scaffold(body: FoldersScreen()));
    final row = find.byKey(const ValueKey('grid-pdf-pdf-alpha'));
    await waitFor(tester, row);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('grid-pdf-select-all')));
    await waitFor(tester, find.text('2 selected'));
    await tap(tester, find.byKey(const ValueKey('grid-pdf-selected-more')));
    await tap(tester, find.text('Details'));
    expect(find.text('Selected PDFs: 2'), findsOneWidget);
    expect(find.text('Total PDF size: 200 B'), findsOneWidget);
    await tap(tester, find.text('Close'));
    expect(await db.query('documents', where: 'deleted_at IS NOT NULL'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Grid PDF category, tags and favorite menus keep one stable library record', (tester) async {
    await insertPdf('grid-label', 'Grid label');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('grid-pdf-grid-label')));
    await folderMenu(tester, 'grid-pdf-grid-label', 'Add to Star', pdf: true);
    for (var attempt = 0; attempt < 50; attempt++) {
      if ((await db.query('documents')).single['is_favorite'] == 1) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect((await db.query('documents')).single['is_favorite'], 1);
    await folderMenu(tester, 'grid-pdf-grid-label', 'Set category', pdf: true);
    await tap(tester, find.text('Insurance'));
    expect((await db.query('documents')).single['category_id'], 'insurance');
    await folderMenu(tester, 'grid-pdf-grid-label', 'Edit tags', pdf: true);
    await tap(tester, find.widgetWithText(CheckboxListTile, 'Important'));
    await tap(tester, find.text('Save tags'));
    expect((await db.query('document_tags')).single['tag_id'], DocumentDefaults.tagId('Important'));
    expect((await db.query('documents')).single['id'], 'grid-label');
    await disposeScreen(tester);
  });

  testWidgets('Storage screen handles unsupported provider and retries without changing files', (tester) async {
    await insertPdf('storage-policy', 'Stored policy');
    // Storage uses real asynchronous filesystem stats; do not wait on a
    // perpetual loading indicator with pumpAndSettle before I/O can complete.
    await tester.pumpWidget(const MaterialApp(home: StorageInformationScreen()));
    await waitFor(tester, find.text('Could not read storage. Retry'));
    await tester.tap(find.text('Could not read storage. Retry'));
    await tester.pump();
    await waitFor(tester, find.text('Could not read storage. Retry'));
    expect((await db.query('documents')).single['id'], 'storage-policy');
    await disposeScreen(tester);
  });



  testWidgets('Grid breadcrumbs return to a verified ancestor and root without changing hierarchy', (tester) async {
    await folderFixture('nav-parent', 'Navigation parent');
    await folderFixture('nav-child', 'Navigation child', parent: 'nav-parent');
    await folderFixture('nav-leaf', 'Navigation leaf', parent: 'nav-child');
    final before = await db.query('folders');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('folder-nav-parent')));
    await tap(tester, find.byKey(const ValueKey('folder-nav-parent')));
    await waitFor(tester, find.byKey(const ValueKey('folder-nav-child')));
    await tap(tester, find.byKey(const ValueKey('folder-nav-child')));
    await waitFor(tester, find.byKey(const ValueKey('folder-nav-leaf')));
    await tap(tester, find.widgetWithText(TextButton, 'Navigation parent'));
    await waitFor(tester, find.byKey(const ValueKey('folder-nav-child')));
    await tap(tester, find.widgetWithText(TextButton, 'Folders'));
    await waitFor(tester, find.byKey(const ValueKey('folder-nav-parent')));
    expect(await db.query('folders'), before);
    await disposeScreen(tester);
  });

  testWidgets('Grid selected PDF recycle commits only selected rows and retains their bytes', (tester) async {
    await insertPdf('folder-trash-a', 'Archive A');
    await insertPdf('folder-trash-b', 'Archive B');
    final source = File('${root.path}/folder-trash-a.pdf')..writeAsStringSync('%PDF-1.4 A');
    final other = File('${root.path}/folder-trash-b.pdf')..writeAsStringSync('%PDF-1.4 B');
    await open(tester, const Scaffold(body: FoldersScreen()));
    final selected = find.byKey(const ValueKey('grid-pdf-folder-trash-a'));
    await waitFor(tester, selected);
    await tester.longPress(selected);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('grid-pdf-delete-selected')));
    for (var i = 0; i < 100 && selected.evaluate().isNotEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    final rows = await db.query('documents', orderBy: 'id');
    expect(rows.first['deleted_at'], isNotNull);
    expect(rows.last['deleted_at'], isNull);
    expect(source.readAsStringSync(), '%PDF-1.4 A');
    expect(other.readAsStringSync(), '%PDF-1.4 B');
    expect(selected, findsNothing);
    await disposeScreen(tester);
  });

  testWidgets('Main Settings opens and forwards appearance changes without changing library', (tester) async {
    SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown':true});
    const storage = MethodChannel('docsgrid/storage');
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'consumeSharedPdfs') return <Object?>[];
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    await insertPdf('main-settings-a', 'Settings policy');
    final before = await db.query('documents');
    final changes = <bool>[];
    await open(tester, DocsGridHome(darkMode:false, onDarkModeChanged:changes.add));
    await waitFor(tester, find.byKey(const ValueKey('tour-settings')));
    await tap(tester, find.byKey(const ValueKey('tour-settings')));
    await waitFor(tester, find.byKey(const ValueKey('tour-settings-dark')));
    await tap(tester, find.byKey(const ValueKey('tour-settings-dark')));
    expect(changes, [true]);
    expect(await db.query('documents'), before);
    await disposeScreen(tester);
  });



  testWidgets('Grid folder move picker excludes source and its descendant, and cancel keeps hierarchy', (tester) async {
    await folderFixture('move-source', 'Source folder');
    await folderFixture('move-child', 'Source child', parent: 'move-source');
    await folderFixture('move-target', 'Target folder');
    final before = await db.query('folders');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('folder-move-source')));
    await folderMenu(tester, 'folder-move-source', 'Move');
    await waitFor(tester, find.text('Move selected folders to'));
    final sheet = find.byType(BottomSheet);
    expect(find.descendant(of: sheet, matching: find.text('Source folder')), findsNothing);
    expect(find.descendant(of: sheet, matching: find.text('Source child')), findsNothing);
    expect(find.descendant(of: sheet, matching: find.text('Target folder')), findsOneWidget);
    // The real picker is a modal sheet with a Select folder button, not a Cancel button.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Move selected folders to'), findsNothing);
    expect(await db.query('folders'), before);
    await disposeScreen(tester);
  });

  testWidgets('Grid single PDF move picker cancellation retains locator and bytes', (tester) async {
    await folderFixture('pdf-dest', 'Destination folder');
    await insertPdf('move-one', 'Single policy');
    final file = File('${root.path}/move-one.pdf')..writeAsStringSync('%PDF-1.4 source');
    final before = await db.query('documents');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('grid-pdf-move-one')));
    await folderMenu(tester, 'grid-pdf-move-one', 'Move to folder', pdf: true);
    await waitFor(tester, find.text('Move PDF to folder'));
    // The real picker is a modal sheet with a Select folder button, not a Cancel button.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Move PDF to folder'), findsNothing);
    expect(await db.query('documents'), before);
    expect(file.readAsStringSync(), '%PDF-1.4 source');
    await disposeScreen(tester);
  });

  testWidgets('Grid PDF rename cancel retains bytes and current document ID', (tester) async {
    await insertPdf('folder-rename-cancel', 'Original policy');
    final file = File('${root.path}/folder-rename-cancel.pdf')..writeAsStringSync('%PDF-1.4 original');
    final before = await db.query('documents');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('grid-pdf-folder-rename-cancel')));
    await folderMenu(tester, 'grid-pdf-folder-rename-cancel', 'Rename', pdf: true);
    await tester.enterText(find.byType(TextField).last, 'Cancelled');
    await tap(tester, find.text('Cancel'));
    expect(await db.query('documents'), before);
    expect(file.readAsStringSync(), '%PDF-1.4 original');
    await disposeScreen(tester);
  });

  testWidgets('Grid reminder cancellation does not create a schedule or modify PDF metadata', (tester) async {
    await insertPdf('folder-reminder-cancel', 'Reminder policy');
    final before = await db.query('documents');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('grid-pdf-folder-reminder-cancel')));
    await folderMenu(tester, 'grid-pdf-folder-reminder-cancel', 'Add to reminder', pdf: true);
    await waitFor(tester, find.text('Add to reminder'));
    await tap(tester, find.text('Cancel'));
    expect(await db.query('reminders'), isEmpty);
    expect(await db.query('documents'), before);
    await disposeScreen(tester);
  });

  testWidgets('Grid selected PDF move cancellation retains all selected records', (tester) async {
    await folderFixture('selected-dest', 'Target folder');
    await insertPdf('selected-move-a', 'Move A');
    await insertPdf('selected-move-b', 'Move B');
    final before = await db.query('documents');
    await open(tester, const Scaffold(body: FoldersScreen()));
    final row = find.byKey(const ValueKey('grid-pdf-selected-move-a'));
    await waitFor(tester, row);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    await tap(tester, find.byKey(const ValueKey('grid-pdf-select-all')));
    await waitFor(tester, find.text('2 selected'));
    await tap(tester, find.byKey(const ValueKey('grid-pdf-move-selected')));
    await waitFor(tester, find.text('Move selected PDFs to'));
    // The real picker is a modal sheet with a Select folder button, not a Cancel button.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Move selected PDFs to'), findsNothing);
    expect(await db.query('documents'), before);
    await disposeScreen(tester);
  });

  testWidgets('ABC stepwise tree parent and root links keep all original folders', (tester) async {
    await folderFixture('tree-parent', 'Tree parent');
    await folderFixture('tree-child', 'Tree child', parent: 'tree-parent');
    await folderFixture('tree-leaf', 'Tree leaf', parent: 'tree-child');
    final before = await db.query('folders');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('folder-tree-parent')));
    await tap(tester,find.byKey(const ValueKey('folder-tree-parent')));
    await waitFor(tester,find.byKey(const ValueKey('folder-tree-child')));
    await tap(tester,find.byKey(const ValueKey('folder-tree-child')));
    await waitFor(tester, find.byKey(const ValueKey('folder-tree-leaf')));

    await tap(tester,find.byIcon(Icons.arrow_drop_down).first);
    await waitFor(tester,find.text('Browse folders'));
    expect(find.text('Up to Tree parent'),findsOneWidget,reason:'The parent should be reachable after opening its child');
    await tap(tester,find.text('Up to Tree parent'));
    await waitFor(tester,find.byKey(const ValueKey('folder-tree-child')));
    await tap(tester,find.byIcon(Icons.arrow_drop_down).first);
    await waitFor(tester,find.text('Browse folders'));
    await tap(tester,find.text('Folders (root)'));
    await waitFor(tester,find.byKey(const ValueKey('folder-tree-parent')));
    expect(await db.query('folders'),before);
    await disposeScreen(tester);
  });

  testWidgets('ABC direct jump tree parent and root links keep all original folders', (tester) async {
    await folderFixture('tree-parent', 'Tree parent');
    await folderFixture('tree-child', 'Tree child', parent: 'tree-parent');
    await folderFixture('tree-leaf', 'Tree leaf', parent: 'tree-child');
    final before = await db.query('folders');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('folder-tree-parent')));
    await tap(tester, find.byIcon(Icons.arrow_drop_down).first);
    await waitFor(tester, find.text('Browse folders'));
    await tap(tester, find.byTooltip('Expand folder'));
    await tap(tester, find.descendant(of: find.byType(BottomSheet),
        matching: find.text('Tree child')));
    await waitFor(tester, find.byKey(const ValueKey('folder-tree-leaf')));

    await tap(tester,find.byIcon(Icons.arrow_drop_down).first);
    await waitFor(tester,find.text('Browse folders'));
    expect(find.text('Up to Tree parent'),findsOneWidget,reason:'The parent should be reachable after opening its child');
    await tap(tester,find.text('Up to Tree parent'));
    await waitFor(tester,find.byKey(const ValueKey('folder-tree-child')));
    await tap(tester,find.byIcon(Icons.arrow_drop_down).first);
    await waitFor(tester,find.text('Browse folders'));
    await tap(tester,find.text('Folders (root)'));
    await waitFor(tester,find.byKey(const ValueKey('folder-tree-parent')));
    expect(await db.query('folders'),before);
    await disposeScreen(tester);
  });

  testWidgets('Grid folder tree expansion opens the chosen child without changing hierarchy', (tester) async {
    await folderFixture('tree-parent', 'Tree parent');
    await folderFixture('tree-child', 'Tree child', parent: 'tree-parent');
    await folderFixture('tree-leaf', 'Tree leaf', parent: 'tree-child');
    final before = await db.query('folders');
    await open(tester, const Scaffold(body: FoldersScreen()));
    await waitFor(tester, find.byKey(const ValueKey('folder-tree-parent')));
    await tap(tester, find.byIcon(Icons.arrow_drop_down).first);
    await waitFor(tester, find.text('Browse folders'));
    await tap(tester, find.byTooltip('Expand folder'));
    await tap(tester, find.descendant(of: find.byType(BottomSheet),
        matching: find.text('Tree child')));
    await waitFor(tester, find.byKey(const ValueKey('folder-tree-leaf')));
    expect(await db.query('folders'), before);
    await disposeScreen(tester);
  });

  testWidgets('Main Home theme action forwards inverse value without changing the library', (tester) async {
    SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
    const storage = MethodChannel('docsgrid/storage');
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'consumeSharedPdfs') {
        return <Object?>[];
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    await insertPdf('theme-source', 'Theme policy');
    final before = await db.query('documents');
    final changes = <bool>[];
    await open(tester, DocsGridHome(darkMode: true, onDarkModeChanged: changes.add));
    await waitFor(tester, find.byTooltip('Switch to light theme'));
    await tap(tester, find.byTooltip('Switch to light theme'));
    expect(changes, [false]);
    expect(await db.query('documents'), before);
    await disposeScreen(tester);
  });

  testWidgets('Main reminder inbox opens safely with empty schedule and closes without changing library', (tester) async {
    SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
    const storage = MethodChannel('docsgrid/storage');
    messenger.setMockMethodCallHandler(storage, (call) async {
      if (call.method == 'consumeSharedPdfs') {
        return <Object?>[];
      }
      throw MissingPluginException(call.method);
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    await insertPdf('inbox-source', 'Inbox policy');
    final before = await db.query('documents');
    await open(tester, DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}));
    await waitFor(tester, find.byKey(const ValueKey('docsgrid-home-reminder-bell')));
    await tap(tester, find.byKey(const ValueKey('docsgrid-home-reminder-bell')));
    await waitFor(tester, find.text('No active reminders.'));
    expect(find.text('Manage all reminders'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('No active reminders.'), findsNothing);
    expect(await db.query('documents'), before);
    expect(await db.query('reminders'), isEmpty);
    await disposeScreen(tester);
  });



  // Drive the production Add PDF / file review flow rather than inspecting source text.
  group('Pending Grid folder import and movement UI', () {
    Future<void> waitForDatabase(WidgetTester tester,
        Future<bool> Function() ready) async {
      for (var i = 0; i < 100; i++) {
        if (await ready()) {
          return;
        }
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await ready(), isTrue, reason: 'Expected database state did not become durable');
    }

    testWidgets('Grid Add PDF cancel at OS picker leaves existing library unchanged', (tester) async {
      await insertPdf('picker-cancel-existing', 'Existing');
      final before = await db.query('documents');
      final picker = AuditFilePicker.install([]);
      await open(tester, const Scaffold(body: FoldersScreen()));
      await tap(tester, find.byTooltip('Add PDF'));
      expect(picker.requests.single, ['pdf']);
      expect(find.text('Add PDF to DocsGrid'), findsNothing);
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('ABC Grid import destination and folder creation cancellation leave PDF in place',(t) async {
    await folderFixture('dest','Target');
    final source=File('${root.path}/abc-review.pdf')..writeAsStringSync('%PDF-1.4 abc');
    AuditFilePicker.install([AuditPickedFile.local(source,'Original.pdf')]);
    await open(t,const Scaffold(body:FoldersScreen()));
    await tap(t,find.byTooltip('Add PDF'));
    await waitFor(t,find.text('Add PDF to DocsGrid'));
    await waitFor(t,find.text('New folder'));
    await tap(t,find.text('New folder'));
    await tap(t,find.text('Cancel').last);
    await tap(t,find.text('Destination folder'));
    await tap(t,find.byKey(const ValueKey('grid-destination-dest')));
    await tap(t,find.byKey(const ValueKey('grid-confirm-destination')));
    await tap(t,find.text('Cancel'));
    expect(await db.query('documents'),isEmpty);
    expect(source.readAsStringSync(),'%PDF-1.4 abc');
    expect(await db.query('folders'),hasLength(1));
    await disposeScreen(t);
  });

    testWidgets('Grid Add PDF review cancel leaves selected source bytes untouched', (tester) async {
      final file = File('${root.path}/folder-review-cancel.pdf')
          ..writeAsStringSync('%PDF-1.4 review cancellation');
      final original = file.readAsStringSync();
      AuditFilePicker.install([AuditPickedFile.local(file, 'Review cancel.pdf')]);
      await open(tester, const Scaffold(body: FoldersScreen()));
      await tap(tester, find.byTooltip('Add PDF'));
      await waitFor(tester, find.text('Add PDF to DocsGrid'));
      final input = find.descendant(of: find.byType(Dialog), matching: find.byType(TextFormField));
      expect(tester.widget<TextFormField>(input).initialValue, 'Review cancel');
      await tap(tester, find.text('Cancel'));
      expect(await db.query('documents'), isEmpty);
      expect(file.readAsStringSync(), original);
      await disposeScreen(tester);
    });

    testWidgets('Grid Add PDF review validates blank name before committing real file', (tester) async {
      final source = File('${root.path}/folder-review-valid.pdf')
          ..writeAsStringSync('%PDF-1.4 reviewed policy');
      final original = source.readAsBytesSync();
      AuditFilePicker.install([AuditPickedFile.local(source, 'Insurance policy.pdf')]);
      await open(tester, const Scaffold(body: FoldersScreen()));
      await tap(tester, find.byTooltip('Add PDF'));
      await waitFor(tester, find.text('Add PDF to DocsGrid'));
      final input = find.descendant(of: find.byType(Dialog), matching: find.byType(TextFormField));
      expect(tester.widget<TextFormField>(input).initialValue, 'Insurance policy');
      await tester.enterText(input, '');
      await tap(tester, find.text('Save PDF'));
      expect(find.text('Add PDF to DocsGrid'), findsOneWidget);
      expect(await db.query('documents'), isEmpty);
      await tester.enterText(find.descendant(of: find.byType(Dialog),
          matching: find.byType(TextFormField)), 'Verified review');
      await tap(tester, find.text('Save PDF'));
      await waitForDatabase(tester, () async => (await db.query('documents')).length == 1);
      final row = (await db.query('documents')).single;
      expect(row['name'], 'Verified review');
      expect(row['category_id'], 'insurance');
      expect(File(row['storage_uri'] as String).readAsBytesSync(), original);
      expect(source.readAsBytesSync(), original);
      await disposeScreen(tester);
    });

    testWidgets('Grid Add PDF reports invalid picked bytes without creating a record', (tester) async {
      final invalid = File('${root.path}/folder-review-invalid.pdf')
          ..writeAsStringSync('not a PDF file');
      AuditFilePicker.install([AuditPickedFile.local(invalid, 'Invalid.pdf')]);
      await open(tester, const Scaffold(body: FoldersScreen()));
      await tap(tester, find.byTooltip('Add PDF'));
      await waitFor(tester, find.textContaining('Duplicates 0 · Failed 1'));
      expect(find.text('Add PDF to DocsGrid'), findsNothing);
      expect(await db.query('documents'), isEmpty);
      expect(invalid.readAsStringSync(), 'not a PDF file');
      await disposeScreen(tester);
    });

    testWidgets('Grid Add PDF picker denial is visibly reported and does not write metadata', (tester) async {
      AuditFilePicker.install([]).error = StateError('fixture picker denied');
      await open(tester, const Scaffold(body: FoldersScreen()));
      await tap(tester, find.byTooltip('Add PDF'));
      await waitFor(tester, find.textContaining('PDF import failed:'));
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Grid confirms a single PDF move and keeps the same identity and bytes', (tester) async {
      await folderFixture('move-confirm-folder', 'Move destination');
      await insertPdf('move-confirm-pdf', 'Move confirmed');
      final old = File('${root.path}/move-confirm-pdf.pdf')
          ..writeAsStringSync('%PDF-1.4 moving original');
      final bytes = old.readAsBytesSync();
      await open(tester, const Scaffold(body: FoldersScreen()));
      await waitFor(tester, find.byKey(const ValueKey('grid-pdf-move-confirm-pdf')));
      await folderMenu(tester, 'grid-pdf-move-confirm-pdf', 'Move to folder', pdf: true);
      await waitFor(tester, find.byKey(const ValueKey('grid-destination-move-confirm-folder')));
      await tap(tester, find.byKey(const ValueKey('grid-destination-move-confirm-folder')));
      await tap(tester, find.byKey(const ValueKey('grid-confirm-destination')));
      await waitForDatabase(tester, () async =>
          (await db.query('documents')).single['folder_id'] == 'move-confirm-folder');
      final row = (await db.query('documents')).single;
      expect(row['id'], 'move-confirm-pdf');
      expect(row['storage_uri'], endsWith('/Move destination/Move confirmed.pdf'));
      expect(File(row['storage_uri'] as String).readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    testWidgets('Grid folder move confirmation changes parent only after valid destination choice', (tester) async {
      await folderFixture('tree-move-a', 'Moving folder');
      await folderFixture('tree-move-b', 'Receiving folder');
      await folderFixture('tree-move-child', 'Child', parent: 'tree-move-a');
      await open(tester, const Scaffold(body: FoldersScreen()));
      await waitFor(tester, find.byKey(const ValueKey('folder-tree-move-a')));
      await folderMenu(tester, 'folder-tree-move-a', 'Move');
      await waitFor(tester, find.byKey(const ValueKey('grid-destination-tree-move-b')));
      expect(find.byKey(const ValueKey('grid-destination-tree-move-a')), findsNothing);
      expect(find.byKey(const ValueKey('grid-destination-tree-move-child')), findsNothing);
      await tap(tester, find.byKey(const ValueKey('grid-destination-tree-move-b')));
      await tap(tester, find.byKey(const ValueKey('grid-confirm-destination')));
      await waitForDatabase(tester, () async =>
          (await db.query('folders', where: 'id = ?', whereArgs: ['tree-move-a'])).single['parent_id'] == 'tree-move-b');
      final rows = await db.query('folders');
      expect(rows, hasLength(3));
      expect(rows.singleWhere((r) => r['id'] == 'tree-move-child')['parent_id'], 'tree-move-a');
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Grid rejected empty folder creation leaves hierarchy intact', (tester) async {
      await folderFixture('keep-folder', 'Keep folder');
      final before = await db.query('folders');
      await open(tester, const Scaffold(body: FoldersScreen()));
      await tap(tester, find.byKey(const ValueKey('tour-grid-create-folder')));
      await tester.enterText(find.byType(TextFormField), '   ');
      await tap(tester, find.text('Save'));
      expect(await db.query('folders'), before);
      expect(find.text('New folder'), findsNothing);
      await disposeScreen(tester);
    });
  });

  group('Pending Main startup and incoming-share paths', () {
    testWidgets('Main startup ignores malformed or missing incoming share entries', (tester) async {
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
      const storage = MethodChannel('docsgrid/storage');
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(storage, (call) async {
        calls.add(call);
        if (call.method == 'consumeSharedPdfs') {
          return [null, 'invalid', {'name': 'no path'},
            {'path': '${root.path}/absent-share.pdf', 'name': 'Missing.pdf'}];
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      await open(tester, DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}));
      for (var i = 0; i < 30; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(calls.where((c) => c.method == 'consumeSharedPdfs'), isNotEmpty);
      expect(calls.where((c) => c.method == 'finishSharedPdf'), isEmpty);
      expect(find.text('Save to DocsGrid'), findsNothing);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Main incoming PDF cancellation acknowledges cancelled outcome and preserves bytes', (tester) async {
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
      final source = File('${root.path}/incoming-cancel.pdf')
          ..writeAsStringSync('%PDF-1.4 incoming cancel');
      final original = source.readAsBytesSync();
      const storage = MethodChannel('docsgrid/storage');
      final calls = <MethodCall>[];
      var supplied = false;
      messenger.setMockMethodCallHandler(storage, (call) async {
        calls.add(call);
        if (call.method == 'consumeSharedPdfs') {
          if (supplied) {
            return <Object?>[];
          }
          supplied = true;
          return [{'path': source.path, 'name': 'Incoming policy.pdf'}];
        }
        if (call.method == 'finishSharedPdf') {
          return true;
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      await open(tester, DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}));
      await waitFor(tester, find.text('Save to DocsGrid'));
      await tap(tester, find.text('Cancel'));
      for (var i = 0; i < 50 && !calls.any((c) => c.method == 'finishSharedPdf'); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(calls.singleWhere((c) => c.method == 'finishSharedPdf').arguments,
          {'path': source.path, 'outcome': 'cancelled'});
      expect(await db.query('documents'), isEmpty);
      expect(source.readAsBytesSync(), original);
      await disposeScreen(tester);
    });

    testWidgets('Main incoming share provider error is shown without importing a phantom PDF', (tester) async {
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
      const storage = MethodChannel('docsgrid/storage');
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'consumeSharedPdfs') {
          throw PlatformException(code: 'DENIED');
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      await open(tester, DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}));
      await waitFor(tester, find.textContaining('Could not import shared PDF:'));
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    for (final (key, label) in [
      ('tour-settings-category', 'Category & Tag'),
      ('tour-settings-smart', 'Smart Collections'),
      ('tour-settings-reminder', 'Reminder'),
      ('tour-settings-activity', 'Activity'),
    ]) {
      testWidgets('Main settings route $label returns without mutating saved PDF', (tester) async {
        SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
        const storage = MethodChannel('docsgrid/storage');
        messenger.setMockMethodCallHandler(storage, (call) async {
          if (call.method == 'consumeSharedPdfs') {
            return <Object?>[];
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
        await insertPdf('settings-route', 'Retained policy');
        final before = await db.query('documents');
        await open(tester, DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}));
        await waitFor(tester, find.byKey(const ValueKey('tour-settings')));
        await tap(tester, find.byKey(const ValueKey('tour-settings')));
        await waitFor(tester, find.byKey(ValueKey(key)));
        await tap(tester, find.byKey(ValueKey(key)));
        expect(find.byKey(ValueKey(key)), findsNothing);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await waitFor(tester, find.byKey(ValueKey(key)));
        expect(await db.query('documents'), before);
        await disposeScreen(tester);
      });
    }
  });



  group('Android first-launch recovery decision through real managed-root probe', () {
    const native = MethodChannel('docsgrid/storage');
    late Directory prior;
    late StorageLocationService android;
    late AppLockController lock;
    late List<MethodCall> calls;
    bool granted = false;
    bool requestGrants = true;
    bool invalidRoot = false;
    bool chooseDenied = false;
    Map<String, String>? chosen;

    int count(String method) => calls.where((c) => c.method == method).length;

    setUp(() async {
      // Existing tests intentionally exercise custom categories and tags.
      // Clear only this isolated fixture database, not any device storage.
      await db.delete('categories', where: 'is_builtin = 0');
      for (final row in await db.query('tags', columns: ['id'])) {
        final id = row['id'] as String;
        if (!DocumentDefaults.isDefaultTagId(id)) {
          await db.delete('tags', where: 'id = ?', whereArgs: [id]);
        }
      }
      SharedPreferences.setMockInitialValues({});
      prior = await root.createTemp('prior_managed_');
      android = StorageLocationService.forTesting(TargetPlatform.android);
      lock = AppLockController();
      calls = [];
      granted = false;
      requestGrants = true;
      invalidRoot = false;
      chooseDenied = false;
      chosen = null;
      addTearDown(lock.dispose);
      addTearDown(() => prior.delete(recursive: true));
      messenger.setMockMethodCallHandler(native, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'hasAllFilesAccess':
            return granted;
          case 'requestAllFilesAccess':
            if (requestGrants) {
              granted = true;
            }
            return requestGrants;
          case 'getOldDocsGridRoots':
            return invalidRoot ? ['content://unresolved/managed'] : [prior.uri.toString()];
          case 'getDocsGridInstallTime':
            return DateTime.utc(2026, 1, 1).millisecondsSinceEpoch;
          case 'chooseRecoveryFolder':
            if (chooseDenied) {
              throw PlatformException(code: 'DENIED');
            }
            return chosen;
          case 'consumeSharedPdfs':
            return <Object?>[];
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
    });

    File oldPdf() {
      final dir = Directory('${prior.path}/Documents')..createSync();
      final file = File('${dir.path}/Previous.pdf')..writeAsStringSync('%PDF-1.4 retained original');
      file.setLastModifiedSync(DateTime.utc(2020));
      return file;
    }

    Future<void> step(WidgetTester tester) async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<void> until(WidgetTester tester, bool Function() predicate) async {
      for (var i = 0; i < 150; i++) {
        if (predicate()) {
          return;
        }
        await step(tester);
      }
      expect(predicate(), isTrue, reason: 'Startup flow did not settle: ${calls.map((c) => c.method).toList()}');
    }

    Future<void> mount(WidgetTester tester) async {
      tester.view.physicalSize = const Size(800, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home: DocsGridHome(
        darkMode: false, onDarkModeChanged: (_) {}, tourLock: lock,
        androidStartupStorage: android,
      )));
    }

    Future<void> click(WidgetTester tester, String label) async {
      await until(tester, () => find.text(label).evaluate().length == 1);
      await tester.tap(find.text(label));
      for (var i = 0; i < 8; i++) {
        await step(tester);
      }
    }

    Future<void> homeReady(WidgetTester tester) async {
      await until(tester, () => count('consumeSharedPdfs') > 0 &&
          find.byType(NavigationBar).evaluate().length == 1);
      for (var i = 0; i < 10; i++) {
        await step(tester);
      }
    }

    testWidgets('First-launch denial never scans old storage or marks installation fresh', (tester) async {
      final file = oldPdf();
      final bytes = file.readAsBytesSync();
      await mount(tester);
      await click(tester, 'Not now');
      await homeReady(tester);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('docsgrid_first_storage_permission_explained_v1'), isTrue);
      expect(prefs.getBool('docsgrid_restore_prompt_shown'), isNot(true));
      expect(count('getOldDocsGridRoots'), 0);
      expect(count('requestAllFilesAccess'), 0);
      expect(file.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    testWidgets('Permission grant happens before read-only empty-root discovery and then starts fresh', (tester) async {
      await mount(tester);
      await click(tester, 'Open settings');
      await homeReady(tester);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('docsgrid_restore_prompt_shown'), isTrue);
      final methods = calls.map((c) => c.method).toList();
      expect(methods.indexOf('requestAllFilesAccess'), greaterThanOrEqualTo(0));
      expect(methods.indexOf('getOldDocsGridRoots'), greaterThan(methods.indexOf('requestAllFilesAccess')));
      expect(find.text('Welcome Back!'), findsNothing);
      expect(prior.listSync(), isEmpty);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });


    for (final allowLater in [false, true]) {
      testWidgets('Android first install rechecks actual OS grant after Settings return or later resume: $allowLater', (tester) async {
        requestGrants=false;
        final previous=oldPdf();
        final bytes=previous.readAsBytesSync();
        await mount(tester);
        if(allowLater) {
          await click(tester,'Not now');
          await homeReady(tester);
        } else {
          await click(tester,'Open settings');
          await until(tester,()=>count('requestAllFilesAccess')==1);
          expect(find.byType(NavigationBar),findsNothing);
        }
        expect(count('getOldDocsGridRoots'),0);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        granted=true;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await until(tester,()=>find.text('Welcome Back!').evaluate().length==1);
        expect(count('getOldDocsGridRoots'),1);
        await click(tester,'Start fresh');
        await homeReady(tester);
        final prefs=await SharedPreferences.getInstance();
        expect(prefs.getBool('docsgrid_restore_prompt_shown'),isTrue);
        expect(previous.readAsBytesSync(),bytes);
        expect(await db.query('documents'),isEmpty);
        await disposeScreen(tester);
      });
    }

    testWidgets('Previously retained SQLite data suppresses unsolicited recovery prompt', (tester) async {
      final retained = File('${root.path}/retained-startup.pdf')
          ..writeAsStringSync('%PDF-1.4 retained database bytes');
      await insertPdf('retained-startup', 'Retained');
      final before = await db.query('documents');
      final bytes = retained.readAsBytesSync();
      await mount(tester);
      await homeReady(tester);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('docsgrid_restore_prompt_shown'), isTrue);
      expect(count('getOldDocsGridRoots'), 0);
      expect(find.text('Allow storage access'), findsNothing);
      expect(await db.query('documents'), before);
      expect(retained.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    for (final fresh in [false, true]) {
      testWidgets('Verified old source is offered; Later or Start fresh never deletes old bytes: $fresh', (tester) async {
        final file = oldPdf();
        final original = file.readAsBytesSync();
        granted = true;
        await mount(tester);
        await until(tester, () => find.text('Welcome Back!').evaluate().length == 1);
        expect(find.textContaining('previous PDF files'), findsOneWidget);
        expect(find.textContaining('Starting fresh never deletes'), findsOneWidget);
        expect(find.byType(NavigationBar), findsNothing);
        await click(tester, fresh ? 'Start fresh' : 'Later');
        await homeReady(tester);
        final prefs = await SharedPreferences.getInstance();
        if (fresh) {
          expect(prefs.getBool('docsgrid_restore_prompt_shown'), isTrue);
          expect(prefs.getString('docsgrid_restore_prompt_snoozed_until'), isNull);
        } else {
          expect(prefs.getBool('docsgrid_restore_prompt_shown'), isNot(true));
          expect(DateTime.parse(prefs.getString('docsgrid_restore_prompt_snoozed_until')!)
              .isAfter(DateTime.now()), isTrue);
        }
        expect(count('getOldDocsGridRoots'), 1);
        expect(file.readAsBytesSync(), original);
        expect(await db.query('documents'), isEmpty);
        await disposeScreen(tester);
      });
    }


    testWidgets('ABC restore detected data opens the previous storage flow',(t) async {
      final file=oldPdf();
      final bytes=file.readAsBytesSync();
      granted=true;
      await mount(t);
      await click(t,'Restore My Data');
      await waitFor(t,find.text('Restore previous DocsGrid data'));
      expect(count('chooseRecoveryFolder'),0);
      expect(file.readAsBytesSync(),bytes);
      await disposeScreen(t);
    });

    for (final denied in [false, true]) {
      testWidgets('Choose another old storage source respects cancel or provider denial: $denied', (tester) async {
        final file = oldPdf();
        final bytes = file.readAsBytesSync();
        granted = true;
        chooseDenied = denied;
        await mount(tester);
        await click(tester, 'Choose Another Location');
        await homeReady(tester);
        expect(count('chooseRecoveryFolder'), 1);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getBool('docsgrid_restore_prompt_shown'), isNot(true));
        expect(await db.query('documents'), isEmpty);
        expect(file.readAsBytesSync(), bytes);
        await disposeScreen(tester);
      });
    }

    testWidgets('Invalid old managed root is not mistaken for an empty new install', (tester) async {
      granted = true;
      invalidRoot = true;
      await mount(tester);
      await homeReady(tester);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('docsgrid_restore_prompt_shown'), isNot(true));
      expect(count('getOldDocsGridRoots'), 1);
      expect(find.text('Welcome Back!'), findsNothing);
      expect(prior.listSync(), isEmpty);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Snoozed recovery does not reopen the prompt or probe storage on restart', (tester) async {
      SharedPreferences.setMockInitialValues({
        'docsgrid_restore_prompt_snoozed_until': DateTime.now().add(const Duration(days: 1)).toIso8601String(),
      });
      final file = oldPdf();
      final bytes = file.readAsBytesSync();
      await mount(tester);
      await homeReady(tester);
      expect(count('getOldDocsGridRoots'), 0);
      expect(find.text('Welcome Back!'), findsNothing);
      expect(file.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });
  });

  group('Incoming shared PDF and reminder startup paths', () {
    const storage = MethodChannel('docsgrid/storage');
    Future<void> io(WidgetTester tester) async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }

    Future<void> waitUntil(WidgetTester tester, bool Function() ready) async {
      for (var i = 0; i < 150; i++) {
        if (ready()) {
          return;
        }
        await io(tester);
      }
      expect(ready(), isTrue);
    }

    for (final duplicate in [false, true]) {
      testWidgets('Main confirms shared PDF and acknowledges committed result without duplicate bytes: $duplicate', (tester) async {
        SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
        final stage = File('${root.path}/f2a0c2a4-4d66-48cd-9b97-292c55511111_shared.pdf')
            ..writeAsStringSync('%PDF-1.4 shared document fixture');
        final bytes = stage.readAsBytesSync();
        if (duplicate) {
          await tester.runAsync(() => DocumentRepository().importScannedPdf(stage, displayName: 'Existing shared PDF'));
        }
        final calls = <MethodCall>[];
        var delivered = false;
        messenger.setMockMethodCallHandler(storage, (call) async {
          calls.add(call);
          if (call.method == 'consumeSharedPdfs') {
            if (delivered) {
              return <Object?>[];
            }
            delivered = true;
            return [{'path': stage.path, 'name': 'Incoming policy.pdf'}];
          }
          if (call.method == 'finishSharedPdf') {
            return true;
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
        await open(tester, DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}));
        await waitFor(tester, find.text('Save to DocsGrid'));
        final field = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextFormField));
        await tester.enterText(field, 'Approved shared PDF');
        await tap(tester, find.text('Save PDF'));
        await waitUntil(tester, () => calls.any((c) => c.method == 'finishSharedPdf'));
        expect(calls.singleWhere((c) => c.method == 'finishSharedPdf').arguments,
            {'path': stage.path, 'outcome': 'committed'});
        final row = (await db.query('documents')).single;
        expect(row['name'], duplicate ? 'Existing shared PDF' : 'Approved shared PDF');
        expect(File(row['storage_uri'] as String).readAsBytesSync(), bytes);
        expect(stage.readAsBytesSync(), bytes);
        if (duplicate) {
          await waitFor(tester, find.text('Already in DocsGrid'));
          await tap(tester, find.text('OK'));
        }
        await disposeScreen(tester);
      });
    }

    testWidgets('Queued reminder to missing document shows error without creating new document', (tester) async {
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
      ReminderNotifications.queueDocumentTap('absent-reminder-pdf');
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'consumeSharedPdfs') {
          return <Object?>[];
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
      await open(tester, DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}));
      await waitFor(tester, find.text('This reminder’s PDF is no longer in the library.'));
      expect(await db.query('documents'), isEmpty);
      expect(ReminderNotifications.takePendingDocumentId(), isNull);
      await disposeScreen(tester);
    });

    for (final accepted in [false, true]) {
      testWidgets('Queued reminder opens existing PDF and records activity using actual native result: $accepted', (tester) async {
        SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
        await insertPdf('reminder-open', 'Reminder source');
        final file = File('${root.path}/reminder-open.pdf')
            ..writeAsStringSync('%PDF-1.4 reminder original');
        final bytes = file.readAsBytesSync();
        ReminderNotifications.queueDocumentTap('reminder-open');
        final calls = <MethodCall>[];
        messenger.setMockMethodCallHandler(storage, (call) async {
          calls.add(call);
          if (call.method == 'consumeSharedPdfs') {
            return <Object?>[];
          }
          if (call.method == 'openPdf') {
            return accepted;
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
        await open(tester, DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}));
        await waitUntil(tester, () => calls.any((c) => c.method == 'openPdf'));
        expect(calls.singleWhere((c) => c.method == 'openPdf').arguments, {'uri': file.uri.toString()});
        if (!accepted) {
          await waitFor(tester, find.textContaining('Could not open reminder PDF:'));
        }
        final row = (await db.query('documents')).single;
        expect(row['id'], 'reminder-open');
        expect(file.readAsBytesSync(), bytes);
        await disposeScreen(tester);
      });
    }
  });



  group('Organization browser real library, pagination and action failures', () {
    late _AuditOrganizationRepository repository;
    late List<String> opened;
    late List<(String, String)> actions;
    late List<(List<String>, String)> bulkActions;
    late List<OrganizationSection> managed;
    bool rejectAction = false;
    bool rejectBulk = false;

    setUp(() {
      repository = _AuditOrganizationRepository();
      opened = [];
      actions = [];
      bulkActions = [];
      managed = [];
      rejectAction = false;
      rejectBulk = false;
    });

    Future<void> addPolicy(String id, String name, {bool deleted = false}) async {
      await insertPdf(id, name, deleted: deleted);
      await db.update('documents', {'category_id': 'insurance'},
          where: 'id = ?', whereArgs: [id]);
      File('${root.path}/$id.pdf').writeAsStringSync('%PDF-1.4 $id');
    }

    Widget screen({OrganizationSection section = OrganizationSection.categories}) =>
        OrganizationBrowserScreen(section: section, repository: repository,
          onManage: (section) async { managed.add(section); },
          onOpen: (id) async { opened.add(id); },
          onAction: (id, action) async {
            actions.add((id, action));
            if (rejectAction) throw StateError('Fixture action rejected');
            if (action == 'favorite') {
              await db.update('documents', {'is_favorite': 1},
                  where: 'id = ?', whereArgs: [id]);
            }
            if (action == 'category') {
              await db.update('documents', {'category_id': 'finance'},
                  where: 'id = ?', whereArgs: [id]);
            }
          },
          onBulkAction: (ids, action) async {
            bulkActions.add((ids, action));
            if (rejectBulk) throw StateError('Fixture bulk action rejected');
          },
        );

    final groupTile = find.byKey(const ValueKey('organization-folder-insurance'));

    Future<void> showInsurance(WidgetTester tester) async {
      await open(tester, screen());
      await waitFor(tester, groupTile);
      await tap(tester, groupTile);
    }

    Future<void> settleData(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('Category browser searches, changes layout and manages without changing saved records', (tester) async {
      await addPolicy('org-search', 'Policy search');
      final before = await db.query('documents');
      await open(tester, screen());
      await waitFor(tester, groupTile);
      await tester.enterText(find.byType(TextField), 'unmatched audit');
      await tester.pumpAndSettle();
      expect(find.text('No matching folders'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Insurance');
      await tester.pumpAndSettle();
      expect(groupTile, findsOneWidget);
      await tap(tester, find.byTooltip('List view'));
      expect(find.byType(ListView), findsOneWidget);
      await tap(tester, find.byTooltip('Manage collections'));
      await waitFor(tester, groupTile);
      expect(managed, [OrganizationSection.categories]);
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('Pin confirmation stores exact category once and cancellation stores nothing', (tester) async {
      await addPolicy('org-pin', 'Pin policy');
      final before = await db.query('documents');
      await open(tester, screen());
      await waitFor(tester, groupTile);
      await tester.ensureVisible(groupTile);
      await tester.longPress(groupTile);
      await tester.pumpAndSettle();
      await tap(tester, find.text('Cancel'));
      expect(await QuickAccessRepository().list(), isEmpty);
      for (var i = 0; i < 2; i++) {
        await tester.ensureVisible(groupTile);
        await tester.longPress(groupTile);
        await tester.pumpAndSettle();
        await tap(tester, find.text('Pin'));
        await settleData(tester);
        final pins = await QuickAccessRepository().list();
        expect(pins.map((pin) => pin.key), ['category:insurance']);
      }
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('Organization opens only eligible active documents and reloads after changing category', (tester) async {
      await addPolicy('org-one', 'Audit first');
      await addPolicy('org-two', 'Audit second');
      await addPolicy('org-trash', 'Audit removed', deleted: true);
      final bytes = File('${root.path}/org-one.pdf').readAsBytesSync();
      await showInsurance(tester);
      await waitFor(tester, find.text('Audit first.pdf'));
      expect(find.text('Audit removed.pdf'), findsNothing);
      await tap(tester, find.text('Audit first.pdf'));
      expect(opened, ['org-one']);
      await tap(tester, find.byTooltip('Grid view'));
      expect(find.byType(GridView), findsOneWidget);
      await tap(tester, find.byTooltip('Actions for Audit first.pdf'));
      await tap(tester, find.text('Toggle Star'));
      await settleData(tester);
      expect((await db.query('documents', where: 'id = ?', whereArgs: ['org-one'])).single['is_favorite'], 1);
      await waitFor(tester, find.byTooltip('Actions for Audit first.pdf'));
      await tap(tester, find.byTooltip('Actions for Audit first.pdf'));
      await tap(tester, find.text('Set category'));
      await settleData(tester);
      expect(find.text('Audit first.pdf'), findsNothing);
      expect(find.text('Audit second.pdf'), findsOneWidget);
      expect(actions, [('org-one', 'favorite'), ('org-one', 'category')]);
      expect((await db.query('documents', where: 'id = ?', whereArgs: ['org-one'])).single['category_id'], 'finance');
      expect(File('${root.path}/org-one.pdf').readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });



    testWidgets('ABC organization explicit next page loads the last policy',(t) async {
      for(var i=0;i<61;i++){await addPolicy('org-$i','Policy $i');}
      await showInsurance(t);
      t.view.physicalSize=const Size(800,13000);
      await t.pumpAndSettle();
      await waitFor(t,find.text('Load more PDFs'));
      await tap(t,find.text('Load more PDFs'));
      await settleData(t);
      expect(find.text('Load more PDFs'),findsNothing);
      expect(find.textContaining('.pdf'),findsNWidgets(61));
      await disposeScreen(t);
    });

    testWidgets('ABC pin by icon and long hold leave no pin when cancelled',(t) async {
      await addPolicy('org-a','Insurance policy');
      await open(t,screen());
      await waitFor(t,groupTile);
      if(find.byTooltip('List view').evaluate().isNotEmpty) await tap(t,find.byTooltip('List view'));
      await tap(t,find.descendant(of:groupTile,matching:find.byTooltip('Pin to Quick Access')));
      await tap(t,find.text('Cancel'));
      await t.longPress(groupTile);
      await t.pumpAndSettle();
      await tap(t,find.text('Cancel'));
      expect(await QuickAccessRepository().list(),isEmpty);
      await disposeScreen(t);
    });
    testWidgets('ABC tiled organization selection follows the tapped IDs',(t) async {
      await addPolicy('org-a','Selection alpha');
      await addPolicy('org-b','Selection beta');
      await showInsurance(t);
      await tap(t,find.byTooltip('Grid view'));
      await t.longPress(find.text('Selection alpha.pdf'));
      await t.pumpAndSettle();
      await tap(t,find.text('Selection beta.pdf'));
      expect(find.text('2 selected'),findsOneWidget);
      await disposeScreen(t);
    });

    testWidgets('Results search clears selection and bulk action receives exact selected IDs', (tester) async {
      await addPolicy('org-a', 'Selection alpha');
      await addPolicy('org-b', 'Selection beta');
      final before = await db.query('documents');
      await showInsurance(tester);
      await waitFor(tester, find.text('Selection alpha.pdf'));
      await tester.longPress(find.text('Selection alpha.pdf'));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      await tap(tester, find.byTooltip('Select loaded PDFs'));
      expect(find.text('2 selected'), findsOneWidget);
      await tap(tester, find.byType(PopupMenuButton<String>));
      await tap(tester, find.text('Share selected'));
      await settleData(tester);
      expect(bulkActions.single.$1, unorderedEquals(['org-a', 'org-b']));
      expect(bulkActions.single.$2, 'share');
      await waitFor(tester, find.text('Selection alpha.pdf'));
      await tester.longPress(find.text('Selection alpha.pdf'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'beta');
      await tester.pump(const Duration(milliseconds: 300));
      await settleData(tester);
      expect(find.text('Selection alpha.pdf'), findsNothing);
      expect(find.text('Selection beta.pdf'), findsOneWidget);
      expect(find.byTooltip('Clear selection'), findsNothing);
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('Failed single and selected actions preserve records and expose an error', (tester) async {
      await addPolicy('org-fail', 'Failure policy');
      final before = await db.query('documents');
      rejectAction = true;
      rejectBulk = true;
      await showInsurance(tester);
      await waitFor(tester, find.byTooltip('Actions for Failure policy.pdf'));
      await tap(tester, find.byTooltip('Actions for Failure policy.pdf'));
      await tap(tester, find.text('Rename'));
      await waitFor(tester, find.text('Could not complete PDF action.'));
      await tester.longPress(find.text('Failure policy.pdf'));
      await tester.pumpAndSettle();
      await tap(tester, find.byType(PopupMenuButton<String>));
      await tap(tester, find.text('Move selected'));
      // The first SnackBar may still be visible. Advance its normal display
      // interval before observing the second failure.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await waitFor(tester, find.text('Could not complete selected PDF action.'));
      expect(bulkActions.single.$1, ['org-fail']);
      expect(await db.query('documents'), before);
      await tap(tester, find.byTooltip('Clear selection'));
      await disposeScreen(tester);
    });

    testWidgets('Organization group and PDF read errors are independently retryable', (tester) async {
      await addPolicy('org-retry', 'Retained policy');
      final before = await db.query('documents');
      repository.failGroups = true;
      await open(tester, screen());
      await waitFor(tester, find.text('Could not load folders. Retry'));
      repository.failGroups = false;
      await tap(tester, find.text('Could not load folders. Retry'));
      await waitFor(tester, groupTile);
      repository.failPage = true;
      await tap(tester, groupTile);
      await waitFor(tester, find.text('Could not load PDFs. Retry'));
      repository.failPage = false;
      await tap(tester, find.text('Could not load PDFs. Retry'));
      await waitFor(tester, find.text('Retained policy.pdf'));
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('Results search without matches shows empty state and returns after clearing', (tester) async {
      await addPolicy('org-empty', 'Find this PDF');
      await showInsurance(tester);
      await waitFor(tester, find.text('Find this PDF.pdf'));
      await tester.enterText(find.byType(TextField), 'no such PDF');
      await tester.pump(const Duration(milliseconds: 300));
      await waitFor(tester, find.text('No matching Grid PDFs'));
      await tester.enterText(find.byType(TextField), '');
      await tester.pump(const Duration(milliseconds: 300));
      await waitFor(tester, find.text('Find this PDF.pdf'));
      expect(await db.query('documents'), hasLength(1));
      await disposeScreen(tester);
    });
  });



  group('Real Home organization callbacks and profile/navigation actions', () {
    const storage = MethodChannel('docsgrid/storage');
    late List<MethodCall> calls;

    setUp(() async {
      calls = [];
      SharedPreferences.setMockInitialValues({
        'docsgrid_restore_prompt_shown': true,
        for (final key in HomeSections.keys) HomeSections.prefix + key: key == 'my_collections' || key == 'quick_access',
      });
      await HomeSections.load();
      messenger.setMockMethodCallHandler(storage, (call) async {
        calls.add(call);
        if (call.method == 'openPdf') return true;
        if (call.method == 'consumeSharedPdfs') return <Object?>[];
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    });

    Future<void> seed(String id, String name, {bool removed = false}) async {
      await insertPdf(id, name, deleted: removed);
      await db.update('documents', {'category_id': 'insurance'}, where: 'id = ?', whereArgs: [id]);
      File('${root.path}/$id.pdf').writeAsStringSync('%PDF-1.4 $id');
    }

    Future<void> home(WidgetTester tester) async {
      await open(tester, const Scaffold(body: DocumentsScreen()));
      await waitFor(tester, find.byKey(const ValueKey('home-organization-card')));
    }

    Future<void> chooseInsurance(WidgetTester tester) async {
      await home(tester);
      await tap(tester, find.byKey(const ValueKey('home-organize-categories')));
      await tap(tester, find.text('View all'));
      await tap(tester, find.byKey(const ValueKey('organization-folder-insurance')));
    }

    Future<void> back(WidgetTester tester) async {
      await tester.pageBack();
      await tester.pumpAndSettle();
    }

    testWidgets('Home category preview opens actual PDF and records activity but keeps file identity', (tester) async {
      await seed('home-org', 'Home policy');
      final bytes = File('${root.path}/home-org.pdf').readAsBytesSync();
      await chooseInsurance(tester);
      await waitFor(tester, find.text('Home policy.pdf'));
      await tap(tester, find.text('Home policy.pdf'));
      for (var i = 0; i < 15; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(calls.singleWhere((c) => c.method == 'openPdf').arguments,
          {'uri': File('${root.path}/home-org.pdf').uri.toString()});
      final row = (await db.query('documents')).single;
      expect(row['id'], 'home-org');
      expect(row['last_opened_at'], isNotNull);
      expect(File('${root.path}/home-org.pdf').readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });


    for(final decision in ['cancel','save','date cancelled']) {
      testWidgets('Home organization reminder validates actual linked document and preserves bytes: $decision', (tester) async {
        await seed('home-reminder-final','Reminder policy');
        final file=File('${root.path}/home-reminder-final.pdf');
        final bytes=file.readAsBytesSync();
        await chooseInsurance(tester);
        await tap(tester,find.byTooltip('Actions for Reminder policy.pdf'));
        // The organization screen intentionally remains busy until the modal
        // action returns. Its indeterminate progress indicator must not be
        // awaited with pumpAndSettle while the reminder dialog is still open.
        Future<void> reminderPress(Finder target) async {
          await waitFor(tester,target);
          await tester.ensureVisible(target);
          await tester.tap(target);
          await tester.pump();
          await tester.pump(const Duration(milliseconds:400));
        }
        await reminderPress(find.text('Add reminder'));
        await waitFor(tester,find.text('Add to reminder'));
        final dialog=find.byType(AlertDialog);
        final fields=find.descendant(of:dialog,matching:find.byType(TextFormField));
        expect(fields,findsNWidgets(2));
        if(decision=='date cancelled') {
          await reminderPress(find.text('Date & time'));
          await waitFor(tester,find.byType(DatePickerDialog));
          await reminderPress(find.descendant(of:find.byType(DatePickerDialog),matching:find.text('Cancel')));
          await waitFor(tester,find.text('Add to reminder'));
        }
        if(decision=='save') {
          await tester.enterText(fields.first,'   ');
          await reminderPress(find.descendant(of:dialog,matching:find.text('Save')));
          expect(find.text('Add to reminder'),findsOneWidget);
          expect(await db.query('reminders'),isEmpty);
          await tester.enterText(fields.first,'  Verify renewal  ');
          await tester.enterText(fields.last,'  Collect premium  ');
          await reminderPress(find.descendant(of:dialog,matching:find.text('Save')));
          for(var i=0;i<80 && (await db.query('reminders')).isEmpty;i++) {
            await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:20)));
            await tester.pump(const Duration(milliseconds:50));
          }
          final row=(await db.query('reminders')).single;
          expect(row['document_id'],'home-reminder-final');
          expect(row['title'],'Verify renewal');
          expect(row['note'],'Collect premium');
          expect(DateTime.parse(row['remind_at_utc'] as String).isAfter(DateTime.now()),isTrue);
        } else {
          await reminderPress(find.descendant(of:dialog,matching:find.text('Cancel')));
          expect(await db.query('reminders'),isEmpty);
        }
        // Require the real action to finish, not just the first dialog frame.
        for(var i=0;i<100 && (dialog.evaluate().isNotEmpty ||
            find.byType(LinearProgressIndicator).evaluate().isNotEmpty);i++) {
          await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:20)));
          await tester.pump(const Duration(milliseconds:50));
        }
        expect(dialog,findsNothing);
        expect(find.byType(LinearProgressIndicator),findsNothing);
        expect((await db.query('documents')).single['id'],'home-reminder-final');
        expect(file.readAsBytesSync(),bytes);
        await disposeScreen(tester);
      });
    }

    testWidgets('Home organization star uses saved record and does not copy original', (tester) async {
      await seed('home-org', 'Home policy');
      final bytes = File('${root.path}/home-org.pdf').readAsBytesSync();
      await chooseInsurance(tester);
      await tap(tester, find.byTooltip('Actions for Home policy.pdf'));
      await tap(tester, find.text('Toggle Star'));
      await waitFor(tester, find.text('Home policy.pdf'));
      expect((await db.query('documents')).single['is_favorite'], 1);
      expect(File('${root.path}/home-org.pdf').readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    // Busy indicators deliberately animate while repository I/O is in flight.
    // Advance real I/O and widget frames together rather than settling an
    // indeterminate progress animation; require the actual database outcome.
    Future<void> bulkTap(WidgetTester tester, Finder finder) async {
      await waitFor(tester, finder);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pump();
    }

    Future<void> waitForBulkResult(WidgetTester tester, Future<bool> Function() ready) async {
      for (var attempt = 0; attempt < 100; attempt++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
        if (await ready() && find.byType(CircularProgressIndicator).evaluate().isEmpty) return;
      }
      expect(await ready(), isTrue, reason: 'Bulk operation did not persist the expected database change');
      expect(find.byType(CircularProgressIndicator), findsNothing);
    }

    testWidgets('Home collection bulk copy creates independent verified file through actual callback', (tester) async {
      await seed('home-org', 'Home policy');
      final bytes = File('${root.path}/home-org.pdf').readAsBytesSync();
      await chooseInsurance(tester);
      await waitFor(tester, find.text('Home policy.pdf'));
      await tester.longPress(find.text('Home policy.pdf'));
      await tester.pumpAndSettle();
      await tap(tester, find.byType(PopupMenuButton<String>));
      await bulkTap(tester, find.text('Copy selected'));
      await waitForBulkResult(tester, () async => (await db.query('documents')).length == 2);
      final rows = await db.query('documents');
      expect(rows, hasLength(2));
      final copied = rows.singleWhere((r) => r['id'] != 'home-org');
      expect(copied['storage_uri'], isNot('${root.path}/home-org.pdf'));
      expect(File(copied['storage_uri'] as String).readAsBytesSync(), bytes);
      expect(File('${root.path}/home-org.pdf').readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    testWidgets('Home organization bulk trash confirms and retains original document bytes', (tester) async {
      await seed('home-org', 'Home policy');
      final bytes = File('${root.path}/home-org.pdf').readAsBytesSync();
      await chooseInsurance(tester);
      await waitFor(tester, find.text('Home policy.pdf'));
      await tester.longPress(find.text('Home policy.pdf'));
      await tester.pumpAndSettle();
      await tap(tester, find.byType(PopupMenuButton<String>));
      await bulkTap(tester, find.text('Move to Recycle Bin'));
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await waitForBulkResult(tester, () async {
        final rows = await db.query('documents');
        return rows.length == 1 && rows.single['deleted_at'] != null;
      });
      final row = (await db.query('documents')).single;
      expect(row['id'], 'home-org');
      expect(row['deleted_at'], isNotNull);
      expect(File(row['storage_uri'] as String).readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    for (final kind in [PinKind.category, PinKind.tag, PinKind.collection]) {
      testWidgets('Home shortcut opens actual organization group: $kind', (tester) async {
        await seed('home-org', 'Home policy');
        final repo = QuickAccessRepository();
        final choice = (await repo.choices(kind)).first;
        await repo.pin(choice);
        final before = await db.query('documents');
        await home(tester);
        final tile = find.descendant(of: find.byType(QuickAccessCard), matching: find.text(choice.name!));
        await tap(tester, tile);
        await waitFor(tester, find.text(choice.name!));
        await back(tester);
        await waitFor(tester, find.byType(QuickAccessCard));
        expect(await db.query('documents'), before);
        await disposeScreen(tester);
      });
    }

    testWidgets('Home folder shortcut resolves real nested ancestors and returns to caller', (tester) async {
      await db.insert('folders', {'id': 'pin-parent', 'name': 'Pin parent', 'created_at': stamp, 'updated_at': stamp});
      await db.insert('folders', {'id': 'pin-child', 'name': 'Pin child', 'parent_id': 'pin-parent',
        'created_at': stamp, 'updated_at': stamp});
      await QuickAccessRepository().pin(const QuickPin(PinKind.folder, 'pin-child'));
      final before = await db.query('folders');
      await home(tester);
      await tap(tester, find.descendant(of: find.byType(QuickAccessCard), matching: find.text('Pin child')));
      await waitFor(tester, find.byType(FoldersScreen));
      expect(find.text('Pin child'), findsWidgets);
      await back(tester);
      await waitFor(tester, find.byType(QuickAccessCard));
      expect(await db.query('folders'), before);
      await disposeScreen(tester);
    });
  });

  group('App tour startup and route ownership', () {
    const storage = MethodChannel('docsgrid/storage');
    late AppLockController lock;

    setUp(() async {
      lock = AppLockController();
      addTearDown(lock.dispose);
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true,
        AppTour.pendingKey: true});
      await HomeSections.load();
      messenger.setMockMethodCallHandler(storage, (call) async {
        if (call.method == 'consumeSharedPdfs') return <Object?>[];
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    });

    Future<void> step(WidgetTester tester) async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 80));
    }

    Future<void> until(WidgetTester tester, bool Function() condition) async {
      for (var i = 0; i < 180; i++) {
        if (condition()) return;
        await step(tester);
      }
      expect(condition(), isTrue);
    }

    Future<void> mount(WidgetTester tester, {bool auto = true}) async {
      tester.view.physicalSize = const Size(800, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home: DocsGridHome(
        darkMode: false, onDarkModeChanged: (_) {}, automaticTour: auto, tourLock: lock)));
    }

    TourSpotlight spotlight(WidgetTester tester) => tester.widget<TourSpotlight>(find.byType(TourSpotlight));
    Future<void> onStep(WidgetTester tester, String anchor) =>
        until(tester, () => find.byType(TourSpotlight).evaluate().length == 1 && spotlight(tester).step.anchor == anchor);
    Future<void> act(WidgetTester tester, String label) async {
      final button = find.descendant(of: find.byType(TourSpotlight), matching: find.text(label));
      await until(tester, () => button.evaluate().length == 1);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await step(tester);
    }

    testWidgets('Automatic first-use tour traverses actual Home Phone and Settings then restores Home without writes', (tester) async {
      await mount(tester);
      await onStep(tester, 'tour-library');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(AppTour.seenKey), isNot(true));
      await act(tester, 'Next');
      await onStep(tester, 'home-organization-card');
      expect(prefs.getBool(AppTour.seenKey), isTrue);
      expect(prefs.getBool(AppTour.pendingKey), isNull);
      await act(tester, 'Back');
      await onStep(tester, 'tour-library');
      for (final anchor in ['home-organization-card', 'home-duplicate-files-card', 'tour-phone-tab',
          'tour-grid-tab', 'tour-settings-custom', 'tour-about']) {
        await act(tester, 'Next');
        await onStep(tester, anchor);
      }
      await act(tester, 'Finish');
      await until(tester, () => find.byType(TourSpotlight).evaluate().isEmpty &&
        find.byType(NavigationBar).evaluate().length == 1);
      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Interrupted first-use tour preserves pending flag and creates no records', (tester) async {
      await mount(tester);
      await onStep(tester, 'tour-library');
      tester.view.physicalSize = const Size(900, 1100);
      await until(tester, () => find.byType(TourSpotlight).evaluate().isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(AppTour.seenKey), isNot(true));
      expect(prefs.getBool(AppTour.pendingKey), isTrue);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Manual App Tour from About includes real profile and Skip returns to original Home', (tester) async {
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true, AppTour.seenKey: true});
      await insertPdf('tour-policy', 'Tour policy');
      final file = File('${root.path}/tour-policy.pdf')..writeAsStringSync('%PDF-1.4 existing document');
      final bytes = file.readAsBytesSync();
      final before = await db.query('documents');
      // DocsGridHome is mounted directly here, bypassing the real AppLockGate
      // that normally initializes the controller before Home becomes visible.
      await lock.load();
      expect(lock.locked, isFalse);
      await mount(tester, auto: false);
      await until(tester, () => find.byTooltip('Settings').evaluate().length == 1);
      await tap(tester, find.byTooltip('Settings'));
      await tap(tester, find.byKey(const ValueKey('tour-about')));
      await tap(tester, find.text('App Tour'));
      await onStep(tester, 'tour-library');
      for (final anchor in ['home-organization-card', 'home-duplicate-files-card', 'tour-phone-tab',
          'tour-grid-tab', 'tour-profile-timing', 'tour-profile-links', 'tour-profile-versions',
          'tour-profile-notes']) {
        await act(tester, 'Next');
        await onStep(tester, anchor);
      }
      await act(tester, 'Skip tour');
      await until(tester, () => find.byType(TourSpotlight).evaluate().isEmpty &&
          find.byType(NavigationBar).evaluate().length == 1);
      expect(tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex, 1);
      expect(await db.query('documents'), before);
      expect(file.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });
  });



  group('Home Grid search, selection and recovery with actual stored PDFs', () {
    Future<void> seed(String id, {bool favorite = false, bool missing = false}) async {
      await insertPdf(id, 'Audit policy $id');
      if (favorite) await db.update('documents', {'is_favorite': 1}, where: 'id = ?', whereArgs: [id]);
      final file = File('${root.path}/$id.pdf');
      if (missing) {
        if (file.existsSync()) file.deleteSync();
      } else {
        file.writeAsStringSync('%PDF-1.4 audit $id');
      }
    }

    Future<void> tick(WidgetTester tester) async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> click(WidgetTester tester, Finder finder) async {
      await waitFor(tester, finder);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tick(tester);
    }

    Future<void> startGrid(WidgetTester tester) async {
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true,
        for (final key in HomeSections.keys) HomeSections.prefix + key: false});
      await HomeSections.load();
      await open(tester, const Scaffold(body: DocumentsScreen()));
      await tester.enterText(find.byKey(const ValueKey('tour-home-search')), 'Audit policy');
      await tester.pump(const Duration(milliseconds: 300));
      await click(tester, find.byKey(const ValueKey('home-search-grid-tab')));
    }

    Future<void> hold(WidgetTester tester, String id) async {
      final tile = find.byKey(ValueKey(id));
      await waitFor(tester, tile);
      await tester.ensureVisible(tile);
      await tester.longPress(tile);
      await tick(tester);
    }

    testWidgets('Grid select all reaches beyond the loaded page and never includes unrelated names', (tester) async {
      for (var i = 0; i < 45; i++) {
        await seed('pagination-$i');
      }
      await insertPdf('not-a-match', 'Unrelated invoice');
      final before = await db.query('documents');
      await startGrid(tester);
      await hold(tester, 'pagination-0');
      await click(tester, find.byTooltip('Select all'));
      await waitFor(tester, find.text('45 selected'));
      expect(find.byTooltip('Clear all selection'), findsOneWidget);
      await click(tester, find.byTooltip('Clear all selection'));
      expect(find.text('45 selected'), findsNothing);
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('Grid query change invalidates prior selected IDs before the next query is loaded', (tester) async {
      await seed('old');
      await seed('new');
      final before = await db.query('documents');
      await startGrid(tester);
      await hold(tester, 'old');
      await click(tester, find.byTooltip('Select all'));
      await waitFor(tester, find.text('2 selected'));
      await tester.enterText(find.byKey(const ValueKey('tour-home-search')), 'Audit policy new');
      await tester.pump(const Duration(milliseconds: 300));
      await tick(tester);
      expect(find.byTooltip('Clear selection'), findsNothing);
      await waitFor(tester, find.byKey(const ValueKey('new')));
      expect(find.byKey(const ValueKey('old')), findsNothing);
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('Confirmed Grid bulk recycle hides selected rows but preserves every PDF byte', (tester) async {
      await seed('trash-a');
      await seed('trash-b');
      final a = File('${root.path}/trash-a.pdf');
      final b = File('${root.path}/trash-b.pdf');
      final first = a.readAsBytesSync(), second = b.readAsBytesSync();
      await startGrid(tester);
      await hold(tester, 'trash-a');
      await click(tester, find.byTooltip('Select all'));
      await waitFor(tester, find.text('2 selected'));
      await click(tester, find.byTooltip('Move selected to Recycle Bin'));
      await click(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await tick(tester);
      final rows = await db.query('documents');
      expect(rows, hasLength(2));
      expect(rows.every((r) => r['deleted_at'] != null), isTrue);
      expect(a.readAsBytesSync(), first);
      expect(b.readAsBytesSync(), second);
      expect(find.byTooltip('Clear selection'), findsNothing);
      await disposeScreen(tester);
    });

    testWidgets('Grid bulk share with missing PDF preserves database and source bytes', (tester) async {
      await seed('share-present');
      await seed('share-missing', missing: true);
      final original = File('${root.path}/share-present.pdf');
      final bytes = original.readAsBytesSync();
      final before = await db.query('documents');
      await startGrid(tester);
      await hold(tester, 'share-present');
      await click(tester, find.byTooltip('Select all'));
      await click(tester, find.byTooltip('Share selected'));
      await waitFor(tester, find.textContaining('Could not share selected PDFs:'));
      expect(await db.query('documents'), before);
      expect(original.readAsBytesSync(), bytes);
      expect(find.byTooltip('Clear selection'), findsNothing);
      await disposeScreen(tester);
    });

    testWidgets('Removing a star from dedicated Grid favorites hides only that row', (tester) async {
      await seed('starred', favorite: true);
      await seed('other', favorite: false);
      final bytes = File('${root.path}/starred.pdf').readAsBytesSync();
      await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
      await waitFor(tester, find.byKey(const ValueKey('starred')));
      expect(find.byKey(const ValueKey('other')), findsNothing);
      await click(tester, find.byTooltip('Actions for Audit policy starred'));
      await click(tester, find.text('Remove from Star'));
      await tick(tester);
      expect((await db.query('documents', where: 'id = ?', whereArgs: ['starred'])).single['is_favorite'], 0);
      expect(find.byKey(const ValueKey('starred')), findsNothing);
      expect(File('${root.path}/starred.pdf').readAsBytesSync(), bytes);
      expect(await db.query('documents'), hasLength(2));
      await disposeScreen(tester);
    });

    testWidgets('Grid document reminder creates real linked record without altering PDF bytes', (tester) async {
      await seed('renewal');
      final bytes = File('${root.path}/renewal.pdf').readAsBytesSync();
      // The actual Grid folder screen exposes this command. Home's search
      // result menu does not; preserve the real reminder creation assertion.
      await open(tester, const Scaffold(body: FoldersScreen()));
      await waitFor(tester, find.byKey(const ValueKey('grid-pdf-renewal')));
      await folderMenu(tester, 'grid-pdf-renewal', 'Add to reminder', pdf: true);
      await waitFor(tester, find.text('Add to reminder'));
      final title = find.widgetWithText(TextField, 'Reminder title');
      final note = find.widgetWithText(TextField, 'Note (optional)');
      await tester.enterText(title, 'Renew policy tomorrow');
      await tester.enterText(note, 'Keep original');
      await click(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Save')));
      await tick(tester);
      final rows = await db.query('reminders');
      expect(rows, hasLength(1));
      expect(rows.single['document_id'], 'renewal');
      expect(rows.single['title'], 'Renew policy tomorrow');
      expect(rows.single['note'], 'Keep original');
      expect(File('${root.path}/renewal.pdf').readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });
  });


  group('Coverage closeout: persisted profiles, reminder editor, collection overrides and trash', () {
    Future<void> flush(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> press(WidgetTester tester, Finder target) async {
      await waitFor(tester, target);
      await tester.ensureVisible(target);
      await tester.tap(target);
      await flush(tester);
    }

    Future<File> physical(String id, String name, {bool deleted = false}) async {
      await insertPdf(id, name, deleted: deleted);
      return File('${root.path}/$id.pdf')..writeAsStringSync('%PDF-1.4 original $id');
    }

    Future<void> profile(WidgetTester tester, String id) async {
      final doc = await DocumentRepository().getById(id);
      expect(doc, isNotNull);
      await open(tester, DocumentProfileScreen(document: doc!));
      await waitFor(tester, find.text('Open document'));
      await flush(tester);
    }

    for (final days in [-1, 0, 1]) {
      testWidgets('Profile expiry calendar status preserves actual document: $days', (tester) async {
        final file = await physical('expiry-status', 'Expiry policy');
        final bytes = file.readAsBytesSync();
        final repo = DocumentProfileRepository();
        await repo.saveExpiry('expiry-status', DateTime.now().add(Duration(days: days)));
        await profile(tester, 'expiry-status');
        expect(find.text(days == -1 ? 'Expired 1 day ago' : days == 0 ? 'Expires today' : '1 day left'), findsOneWidget);
        final before = await db.query('documents');
        await press(tester, find.byTooltip('Edit expiry date'));
        await press(tester, find.text('Cancel'));
        expect(await db.query('documents'), before);
        await press(tester, find.text('+ Set reminder'));
        await press(tester, find.text('30 days before'));
        expect(find.textContaining('That reminder date is already past'), findsOneWidget);
        expect(await db.query('reminders'), isEmpty);
        expect(file.readAsBytesSync(), bytes);
        await disposeScreen(tester);
      });
    }


    testWidgets('ABC profile cancellation retains expiry; unavailable PDF reports error',(t) async {
      final file=await physical('expiry-abc','Policy');
      await DocumentProfileRepository().saveExpiry('expiry-abc',DateTime.now());
      await profile(t,'expiry-abc');
      await press(t,find.byTooltip('Remove expiry date'));
      await press(t,find.text('Cancel'));
      expect(find.text('Expires today'),findsOneWidget);
      file.deleteSync();
      await press(t,find.text('Open document'));
      expect(find.textContaining('Could not open'),findsWidgets);
      expect(await db.query('documents'),hasLength(1));
      await disposeScreen(t);
    });
    testWidgets('ABC profile opens the other version without removing either record',(t) async {
      await physical('a','Original');
      await physical('b','Latest');
      await profile(t,'a');
      await press(t,find.byTooltip('Link another version'));
      await press(t,find.text('Latest.pdf'));
      await press(t,find.text('New current version'));
      await waitFor(t,find.text('Previous version'));
      await press(t,find.widgetWithText(ListTile,'Latest.pdf'));
      await waitFor(t,find.widgetWithText(ListTile,'Original.pdf'));
      expect(await db.query('documents'),hasLength(2));
      await disposeScreen(t);
    });

    testWidgets('Profile expiry reminder creates a linked durable 9 AM alert and opens manager', (tester) async {
      final file = await physical('expiry-alert', 'Expiring policy');
      final bytes = file.readAsBytesSync();
      final date = DateTime.now().add(const Duration(days: 45));
      await DocumentProfileRepository().saveExpiry('expiry-alert', date);
      await profile(tester, 'expiry-alert');
      await press(tester, find.text('+ Set reminder'));
      await press(tester, find.text('7 days before'));
      await waitFor(tester, find.text('View reminders'));
      final row = (await db.query('reminders')).single;
      expect(row['document_id'], 'expiry-alert');
      expect(row['title'], 'Expiry: Expiring policy');
      final expected = DateTime(date.year, date.month, date.day - 7, 9);
      expect(DateTime.parse(row['remind_at_utc'] as String).isAtSameMomentAs(expected), isTrue);
      await press(tester, find.text('View reminders'));
      await waitFor(tester, find.text('Expiry: Expiring policy'));
      await tester.pageBack();
      await flush(tester);
      expect(find.text('View reminders'), findsOneWidget);
      expect(await db.query('reminders'), hasLength(1));
      expect(file.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    testWidgets('Profile links real selected PDF, navigates to it, cancels then removes relationship', (tester) async {
      final a = await physical('profile-a', 'Primary policy');
      final b = await physical('profile-b', 'Related invoice');
      final bytesA = a.readAsBytesSync(), bytesB = b.readAsBytesSync();
      final repository = DocumentProfileRepository();
      await profile(tester, 'profile-a');
      await press(tester, find.byTooltip('Link document'));
      await press(tester, find.text('Related invoice.pdf'));
      await waitFor(tester, find.text('1 linked PDF available'));
      expect((await repository.read('profile-a')).links, ['profile-b']);
      await press(tester, find.text('Related invoice.pdf'));
      await waitFor(tester, find.text('No linked PDFs yet'));
      await tester.pageBack();
      await tester.pumpAndSettle();
      await flush(tester);
      await tester.pumpAndSettle();
      await press(tester, find.byTooltip('Remove link'));
      await press(tester, find.text('Cancel'));
      expect((await repository.read('profile-a')).links, ['profile-b']);
      await press(tester, find.byTooltip('Remove link'));
      await press(tester, find.text('Remove'));
      expect((await repository.read('profile-a')).links, isEmpty);
      expect(await db.query('documents'), hasLength(2));
      expect(a.readAsBytesSync(), bytesA);
      expect(b.readAsBytesSync(), bytesB);
      await disposeScreen(tester);
    });

    for (final newer in [true, false]) {
      testWidgets('Profile version choice updates both metadata records atomically: $newer', (tester) async {
        final a = await physical('version-a', 'Current policy');
        final b = await physical('version-b', 'Other policy');
        final bytesA = a.readAsBytesSync(), bytesB = b.readAsBytesSync();
        final repository = DocumentProfileRepository();
        await profile(tester, 'version-a');
        await press(tester, find.byTooltip('Link another version'));
        await press(tester, find.text('Other policy.pdf'));
        await press(tester, find.text(newer ? 'New current version' : 'Oldest previous version'));
        await waitFor(tester, find.text('Previous version'));
        final expected = newer ? ['version-b', 'version-a'] : ['version-a', 'version-b'];
        expect((await repository.read('version-a')).versions, expected);
        expect((await repository.read('version-b')).versions, expected);
        final tile = find.widgetWithText(ListTile, 'Other policy.pdf');
        await press(tester, find.descendant(of: tile, matching: find.byTooltip('Remove version link')));
        await press(tester, find.text('Remove'));
        expect((await repository.read('version-a')).versions, isEmpty);
        expect((await repository.read('version-b')).versions, isEmpty);
        expect(a.readAsBytesSync(), bytesA);
        expect(b.readAsBytesSync(), bytesB);
        await disposeScreen(tester);
      });
    }

    testWidgets('Profile corrupt metadata offers retry, then reads repaired record without overwriting bytes', (tester) async {
      final file = await physical('profile-retry', 'Repair policy');
      final bytes = file.readAsBytesSync();
      final document = (await DocumentRepository().getById('profile-retry'))!;
      await db.update('documents', {'metadata_json': '{broken'}, where: 'id = ?', whereArgs: ['profile-retry']);
      await open(tester, DocumentProfileScreen(document: document));
      await waitFor(tester, find.text('Could not load profile. Retry'));
      expect((await db.query('documents')).single['metadata_json'], '{broken');
      await db.update('documents', {'metadata_json': '{}'}, where: 'id = ?', whereArgs: ['profile-retry']);
      await press(tester, find.text('Could not load profile. Retry'));
      await waitFor(tester, find.text('Open document'));
      expect(file.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    testWidgets('Reminder editor rejects empty title then saves repeat and edits same identity', (tester) async {
      await open(tester, const RemindersScreen());
      await press(tester, find.text('Add reminder'));
      await press(tester, find.text('Save'));
      expect(find.text('New reminder'), findsOneWidget);
      expect(await db.query('reminders'), isEmpty);
      await tester.enterText(find.widgetWithText(TextField, 'Reminder title'), 'Annual renewal');
      await tester.enterText(find.widgetWithText(TextField, 'Note (optional)'), 'Review exclusions');
      await press(tester, find.text('Does not repeat'));
      await press(tester, find.text('Weekly').last);
      await press(tester, find.text('Save'));
      await waitFor(tester, find.text('Annual renewal'));
      final initial = (await db.query('reminders')).single;
      expect(initial['recurrence_rule'], 'weekly');
      expect(initial['note'], 'Review exclusions');
      await press(tester, find.byType(PopupMenuButton<String>));
      await press(tester, find.text('Edit'));
      await tester.enterText(find.widgetWithText(TextField, 'Reminder title'), 'Updated renewal');
      await press(tester, find.text('Weekly'));
      await press(tester, find.text('Daily').last);
      await press(tester, find.text('Update'));
      await waitFor(tester, find.text('Updated renewal'));
      final updated = (await db.query('reminders')).single;
      expect(updated['id'], initial['id']);
      expect(updated['recurrence_rule'], 'daily');
      expect(updated['note'], initial['note']);
      await disposeScreen(tester);
    });

    testWidgets('Reminder snooze and duplicate preserve linked PDF and repeat anchor', (tester) async {
      final file = await physical('reminder-anchor', 'Anchor policy');
      final bytes = file.readAsBytesSync();
      final when = DateTime.now().add(const Duration(days: 10)).toUtc().toIso8601String();
      await db.insert('reminders', {'id': 'anchor-alert', 'document_id': 'reminder-anchor',
        'title': 'Anchor reminder', 'remind_at_utc': when, 'timezone_id': 'UTC',
        'recurrence_rule': 'weekly', 'enabled': 1, 'status': 'scheduled',
        'next_fire_at_utc': when, 'created_at': stamp, 'updated_at': stamp});
      await open(tester, const RemindersScreen());
      await press(tester, find.byType(PopupMenuButton<String>));
      await press(tester, find.text('Snooze 1 day'));
      final snoozed = (await db.query('reminders')).single;
      expect(snoozed['remind_at_utc'], when);
      expect(snoozed['snoozed_until'], isNotNull);
      await press(tester, find.byType(PopupMenuButton<String>));
      await press(tester, find.text('Duplicate'));
      await waitFor(tester, find.text('Anchor reminder (copy)'));
      final rows = await db.query('reminders');
      expect(rows, hasLength(2));
      final copy = rows.singleWhere((r) => r['id'] != 'anchor-alert');
      expect(copy['document_id'], 'reminder-anchor');
      expect(copy['recurrence_rule'], 'weekly');
      expect(copy['remind_at_utc'], when);
      expect(file.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    testWidgets('Smart hybrid exclusions and explicit outside-rule inclusion survive future matches', (tester) async {
      await physical('hybrid-a', 'Policy alpha');
      await physical('hybrid-b', 'Policy beta');
      await physical('hybrid-c', 'Invoice');
      final before = await db.query('documents');
      await open(tester, const SmartCollectionsScreen());
      await press(tester, find.text('New collection'));
      await tester.enterText(find.byType(TextField).at(0), 'Hybrid policies');
      await tester.enterText(find.byType(TextField).at(1), 'Policy');
      await flush(tester);
      await press(tester, find.text('Choose PDFs'));
      await press(tester, find.widgetWithText(CheckboxListTile, 'Show matching PDFs only'));
      await press(tester, find.widgetWithText(CheckboxListTile, 'Policy beta.pdf'));
      await press(tester, find.widgetWithText(CheckboxListTile, 'Invoice.pdf'));
      await press(tester, find.text('Done'));
      await press(tester, find.text('Save collection'));
      final item = (await db.query('smart_collections')).single;
      expect(item['selection_mode'], 'hybrid_v2');
      expect(jsonDecode(item['included_ids_json'] as String), ['hybrid-c']);
      expect(jsonDecode(item['excluded_ids_json'] as String), ['hybrid-b']);
      expect(await db.query('documents'), before);
      await physical('hybrid-future', 'Policy future');
      await tester.scrollUntilVisible(find.text('Hybrid policies'), 160);
      await press(tester, find.text('Hybrid policies'));
      await waitFor(tester, find.text('Policy future.pdf'));
      expect(find.text('Policy beta.pdf'), findsNothing);
      expect(find.text('Invoice.pdf'), findsOneWidget);
      expect(find.text('Policy alpha.pdf'), findsOneWidget);
      await press(tester, find.descendant(of: find.widgetWithText(ListTile, 'Invoice.pdf'), matching: find.byType(PopupMenuButton<String>)));
      await press(tester, find.text('Details'));
      await waitFor(tester, find.text('Full PDF name'));
      await press(tester, find.text('Close'));
      expect(await db.query('documents'), hasLength(4));
      await disposeScreen(tester);
    });

    testWidgets('Smart all-PDF collection requires explicit confirmation, then excludes deleted records', (tester) async {
      await physical('all-active', 'Active policy');
      await physical('all-deleted', 'Deleted policy', deleted: true);
      final before = await db.query('documents');
      await open(tester, const SmartCollectionsScreen());
      await press(tester, find.text('New collection'));
      await tester.enterText(find.byType(TextField).at(0), 'All active PDFs');
      await flush(tester);
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save collection')).onPressed, isNotNull);
      await press(tester, find.text('Save collection'));
      await press(tester, find.text('Keep editing'));
      expect(await db.query('smart_collections'), isEmpty);
      await press(tester, find.text('Save collection'));
      await press(tester, find.text('Save all PDFs'));
      await tester.scrollUntilVisible(find.text('All active PDFs'), 160);
      await press(tester, find.text('All active PDFs'));
      expect(find.text('Active policy.pdf'), findsOneWidget);
      expect(find.text('Deleted policy.pdf'), findsNothing);
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('Home recycle restores actual archived PDF and never restores missing bytes', (tester) async {
      final file = await physical('trash-good', 'Archived policy', deleted: true);
      await insertPdf('trash-missing', 'Missing archive', deleted: true);
      final missing = File('${root.path}/trash-missing.pdf');
      if (missing.existsSync()) missing.deleteSync();
      final bytes = file.readAsBytesSync();
      await openHome(tester);
      await press(tester, find.byKey(const ValueKey('tour-recycle-bin')));
      await press(tester, find.byKey(const ValueKey('recycle-pdf-menu-trash-missing')));
      await press(tester, find.text('Restore'));
      await waitFor(tester, find.text('PDF Recycle Bin action failed'));
      await press(tester, find.text('Close').last);
      expect((await db.query('documents', where: 'id = ?', whereArgs: ['trash-missing'])).single['deleted_at'], isNotNull);
      await press(tester, find.byKey(const ValueKey('recycle-pdf-menu-trash-good')));
      await press(tester, find.text('Restore'));
      await flush(tester);
      expect((await db.query('documents', where: 'id = ?', whereArgs: ['trash-good'])).single['deleted_at'], isNull);
      expect(file.readAsBytesSync(), bytes);
      expect(find.byKey(const ValueKey('recycle-pdf-trash-missing')), findsOneWidget);
      expect(find.byKey(const ValueKey('recycle-pdf-trash-good')), findsNothing);
      await disposeScreen(tester);
    });

    testWidgets('Home search adds star and opens profile using stable real document identity', (tester) async {
      final file = await physical('star-profile', 'Star profile policy');
      final bytes = file.readAsBytesSync();
      await openHome(tester);
      await searchGrid(tester, 'Star profile');
      await documentAction(tester, 'Star profile policy', 'Add to Star');
      expect((await db.query('documents')).single['is_favorite'], 1);
      await documentAction(tester, 'Star profile policy', 'Document Profile');
      await waitFor(tester, find.text('Open document'));
      expect(find.text('Star profile policy.pdf'), findsOneWidget);
      expect((await db.query('documents')).single['id'], 'star-profile');
      expect(file.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });
  });


  group('Coverage closeout: labels and collections through real SQLite screens', () {
    Future<void> flush(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    Future<void> press(WidgetTester tester, Finder finder) async {
      await waitFor(tester, finder);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await flush(tester);
    }

    testWidgets('Category UI saves rename, rejects invalid names, and deletes only the label', (tester) async {
      await insertPdf('category-closeout', 'Category source');
      final pdf = File('${root.path}/category-closeout.pdf')..writeAsStringSync('%PDF-1.4 category source');
      final bytes = pdf.readAsBytesSync();
      await open(tester, const Scaffold(body: CategoriesScreen(categoriesOnly: true)));
      await press(tester, find.text('Add'));
      await press(tester, find.text('Save'));
      await waitFor(tester, find.textContaining('Name cannot be empty.'));
      await press(tester, find.text('Add'));
      await tester.enterText(find.byType(TextField), 'AAA coverage category');
      await press(tester, find.text('Save'));
      await waitFor(tester, find.text('AAA coverage category'));
      final category = (await db.query('categories', where: 'name = ?', whereArgs: ['AAA coverage category'])).single;
      await db.update('documents', {'category_id': category['id']}, where: 'id = ?', whereArgs: ['category-closeout']);
      Future<void> menu(String name, String action) async {
        final row = find.ancestor(of: find.text(name), matching: find.byType(ListTile));
        await press(tester, find.descendant(of: row, matching: find.byType(PopupMenuButton<String>)));
        await press(tester, find.text(action));
      }
      await menu('AAA coverage category', 'Rename');
      await tester.enterText(find.byType(TextField), 'AAA renamed coverage category');
      await press(tester, find.text('Save'));
      await waitFor(tester, find.text('AAA renamed coverage category'));
      expect((await db.query('categories', where: 'id = ?', whereArgs: [category['id']])).single['name'],
          'AAA renamed coverage category');
      await menu('AAA renamed coverage category', 'Delete');
      await press(tester, find.text('Cancel'));
      expect(await db.query('categories', where: 'id = ?', whereArgs: [category['id']]), hasLength(1));
      await menu('AAA renamed coverage category', 'Delete');
      await press(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(await db.query('categories', where: 'id = ?', whereArgs: [category['id']]), isEmpty);
      expect((await db.query('documents')).single['category_id'], isNull);
      expect(pdf.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    testWidgets('Tag UI rename and deletion preserve original PDF and remove only exact assignment', (tester) async {
      await insertPdf('tag-closeout', 'Tag source');
      final pdf = File('${root.path}/tag-closeout.pdf')..writeAsStringSync('%PDF-1.4 tag source');
      final bytes = pdf.readAsBytesSync();
      await open(tester, const Scaffold(body: CategoriesScreen(tagsOnly: true)));
      await press(tester, find.text('Add'));
      await tester.enterText(find.byType(TextField), 'Coverage test label');
      await press(tester, find.text('Save'));
      final row = (await db.query('tags', where: 'name = ?', whereArgs: ['Coverage test label'])).single;
      await db.insert('document_tags', {'document_id': 'tag-closeout', 'tag_id': row['id']});
      final chip = find.widgetWithText(InputChip, 'Coverage test label');
      await press(tester, chip);
      await tester.enterText(find.byType(TextField), 'Updated coverage label');
      await press(tester, find.text('Save'));
      final updated = find.widgetWithText(InputChip, 'Updated coverage label');
      await waitFor(tester, updated);
      final widget = tester.widget<InputChip>(updated);
      expect(widget.onDeleted, isNotNull);
      widget.onDeleted!();
      await flush(tester);
      await press(tester, find.text('Cancel'));
      expect(await db.query('document_tags'), hasLength(1));
      tester.widget<InputChip>(updated).onDeleted!();
      await flush(tester);
      await press(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(await db.query('tags', where: 'id = ?', whereArgs: [row['id']]), isEmpty);
      expect(await db.query('document_tags'), isEmpty);
      expect((await db.query('documents')).single['id'], 'tag-closeout');
      expect(pdf.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    for (final (action, label) in [
      ('permanently_deleted', 'PDF permanently deleted'),
      ('folder_trash_pdf_permanently_deleted', 'PDF permanently deleted'),
      ('folder_tree_permanently_deleted', 'Folder permanently deleted'),
      ('category_deleted', 'Category deleted'),
      ('tag_deleted', 'Tag deleted'),
      ('restored', 'Restored from Recycle Bin'),
      ('restored_to_phone', 'Restored to Phone'),
      ('folder_tree_restored', 'Folder restored'),
      ('storage_migrated', 'PDF storage location changed'),
      ('relinked', 'PDF reconnected'),
      ('relinked_after_reinstall', 'PDF reconnected after reinstall'),
      ('recovered_after_reinstall', 'PDF recovered after reinstall'),
      ('reminder_updated', 'Reminder updated'),
      ('reminder_snoozed', 'Reminder snoozed'),
      ('reminder_enabled', 'Reminder enabled'),
      ('reminder_disabled', 'Reminder disabled'),
      ('reminder_deleted', 'Reminder deleted'),
      ('reminder_completed', 'Reminder completed'),
      ('full_backup_created', 'Full backup created'),
      ('database_backup_created', 'Database backup created'),
      ('metadata_snapshot_restored', 'Saved library information restored'),
      ('backup_deleted', 'Backup deleted'),
    ]) {
      testWidgets('Activity UI maps $action to exact label and preserves record', (tester) async {
        await db.insert('history', {'id': 'activity-closeout', 'action': action,
          'details_json': jsonEncode({'name': 'Saved item'}), 'created_at': stamp});
        await open(tester, const HistoryScreen());
        expect(find.text(label), findsOneWidget);
        expect(find.textContaining('Saved item'), findsOneWidget);
        expect((await db.query('history')).single['action'], action);
        await disposeScreen(tester);
      });
    }

    testWidgets('Smart collection duplicate name refuses write; editing manual filter preserves identity and deleting preserves PDFs', (tester) async {
      await insertPdf('manual-doc', 'Manual policy');
      await insertPdf('other-doc', 'Other invoice');
      final original = await db.query('documents');
      await db.insert('smart_collections', {'id': 'manual-collection', 'name': 'AAA manual collection',
        'query_text': '', 'selection_mode': 'manual_v2',
        'included_ids_json': jsonEncode(['manual-doc']), 'excluded_ids_json': '[]',
        'created_at': stamp, 'updated_at': stamp});
      await open(tester, const SmartCollectionsScreen());
      await press(tester, find.text('New collection'));
      await tester.enterText(find.byType(TextField).at(0), 'AAA manual collection');
      await tester.enterText(find.byType(TextField).at(1), 'Policy');
      await press(tester, find.text('Save collection'));
      await waitFor(tester, find.text('A Smart Collection with this name already exists.'));
      expect(await db.query('smart_collections'), hasLength(1));
      Future<void> menu(String name, String action) async {
        final row = find.ancestor(of: find.text(name), matching: find.byType(ListTile));
        await tester.scrollUntilVisible(row, 300);
        await press(tester, find.descendant(of: row, matching: find.byType(PopupMenuButton<String>)));
        await press(tester, find.text(action));
      }
      await menu('AAA manual collection', 'Edit');
      await tester.enterText(find.byType(TextField).at(0), 'AAA updated manual collection');
      await press(tester, find.text('Save changes'));
      final updated = (await db.query('smart_collections')).single;
      expect(updated['id'], 'manual-collection');
      expect(updated['name'], 'AAA updated manual collection');
      expect(updated['selection_mode'], 'manual_v2');
      expect(jsonDecode(updated['included_ids_json'] as String), ['manual-doc']);
      await menu('AAA updated manual collection', 'Delete');
      await press(tester, find.text('Cancel'));
      expect(await db.query('smart_collections'), hasLength(1));
      await menu('AAA updated manual collection', 'Delete');
      await press(tester, find.widgetWithText(FilledButton, 'Delete'));
      expect(await db.query('smart_collections'), isEmpty);
      expect(await db.query('documents'), original);
      await disposeScreen(tester);
    });
  });


  group('Final real storage accounting and Smart Collection safety', () {
    Future<void> flush(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds:20)));
        await tester.pump(const Duration(milliseconds:50));
      }
    }
    Future<void> press(WidgetTester tester, Finder finder) async {
      await waitFor(tester,finder);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await flush(tester);
    }
    for (final invalidSize in [false,true]) {
      testWidgets('Storage counts unique nested backup bytes, clears only regeneratable previews: invalid size=$invalidSize', (tester) async {
        await insertPdf('storage-final','Stored policy');
        final original=File('${root.path}/storage-final.pdf')..writeAsStringSync('%PDF-1.4 original');
        final cache=Directory('${root.path}/docsgrid/Cache/Thumbnails')..createSync(recursive:true);
        final preview=File('${cache.path}/final.png')..writeAsBytesSync(List.filled(2048,1));
        final preserved=File('${cache.path}/keep.pdf')..writeAsStringSync('keep');
        final folders=Directory('${root.path}/docsgrid_folder_previews_v1')..createSync(recursive:true);
        final metadata=File('${folders.path}/final.json')..writeAsStringSync('{}');
        const native=MethodChannel('docsgrid/storage');
        final queries=<String>[];
        messenger.setMockMethodCallHandler(native,(call) async {
          if(call.method=='getFreeStorageBytes') return 1073741824;
          if(call.method=='listDirectory') {
            final uri=(call.arguments as Map)['uri'] as String;
            queries.add(uri);
            if(uri=='content://fixture/backups') {
              return [
                {'name':'nested','uri':'content://fixture/nested','isDirectory':true},
                {'name':'one.zip','uri':'content://fixture/one','isDirectory':false,'size':1048576},
              ];
            }
            return [
              {'name':'one.zip','uri':'content://fixture/one','isDirectory':false,'size':1048576},
              {'name':'two.zip','uri':'content://fixture/two','isDirectory':false,'size':invalidSize?-1:1048576},
              {'name':'cycle','uri':'content://fixture/backups','isDirectory':true},
            ];
          }
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(native,null));
        addTearDown(() {
          for(final file in [preview,preserved,metadata,original]) {
            if(file.existsSync()) file.deleteSync();
          }
        });
        tester.view.physicalSize=const Size(800,1600);
        tester.view.devicePixelRatio=1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(MaterialApp(home:StorageInformationScreen(locationsForTesting:() async => {
          'rootUri':'file:///storage/emulated/0/DocsGrid',
          'backupsUri':'content://fixture/backups',
          'databaseUri':'content://fixture/nested',
          'recoveryUri':'content://fixture/backups',
        })));
        await waitFor(tester,find.text('DocsGrid storage usage'));
        expect(queries.toSet(),{'content://fixture/backups','content://fixture/nested'});
        expect(find.text('1.00 GB'),findsOneWidget);
        if(invalidSize) {
          expect(find.text('Total unavailable. Some storage details could not be read.'),findsOneWidget);
        } else {
          expect(find.text('2.0 MB'),findsOneWidget);
          expect(find.byKey(const ValueKey('storage-usage-total')),findsOneWidget);
        }
        final clear=find.widgetWithText(OutlinedButton,'Clear cache');
        await press(tester,clear);
        await press(tester,find.text('Cancel'));
        expect(preview.existsSync(),isTrue);
        await press(tester,clear);
        await press(tester,find.descendant(of:find.byType(AlertDialog),matching:find.text('Clear Cache')));
        for(var i=0;i<50 && (preview.existsSync() || metadata.existsSync());i++) {
          await flush(tester);
        }
        expect(preview.existsSync(),isFalse);
        expect(metadata.existsSync(),isFalse);
        expect(preserved.readAsStringSync(),'keep');
        expect(original.readAsStringSync(),'%PDF-1.4 original');
        expect((await db.query('documents')).single['id'],'storage-final');
        await waitFor(tester,find.text('DocsGrid storage usage'));
        await disposeScreen(tester);
      });
    }

    testWidgets('Collection editor creates a tag, requires confirmation for no filter, preserves source PDF', (tester) async {
      await insertPdf('collection-final','Final policy');
      final before=await db.query('documents');
      await open(tester,const SmartCollectionsScreen());
      await press(tester,find.text('New collection'));
      await tester.enterText(find.byType(TextField).first,'Final all collection');
      await press(tester,find.text('New tag'));
      await tester.enterText(find.widgetWithText(TextField,'Tag name'),'Unique final tag');
      await press(tester,find.text('Create tag'));
      final tag=find.widgetWithText(FilterChip,'Unique final tag');
      await waitFor(tester,tag);
      expect(tester.widget<FilterChip>(tag).selected,isTrue);
      await press(tester,tag);
      expect(tester.widget<FilterChip>(tag).selected,isFalse);
      await press(tester,find.text('Save collection'));
      await waitFor(tester,find.text('No filter selected'));
      await press(tester,find.text('Keep editing'));
      expect(await db.query('smart_collections'),isEmpty);
      await press(tester,find.text('Save collection'));
      await press(tester,find.text('Save all PDFs'));
      expect((await db.query('smart_collections')).single['name'],'Final all collection');
      expect(await db.query('documents'),before);
      expect(await db.query('tags',where:'name = ?',whereArgs:['Unique final tag']),hasLength(1));
      await disposeScreen(tester);
    });

    testWidgets('Manual collection results open the exact document and record history without modifying source bytes', (tester) async {
      await insertPdf('collection-open','Open policy');
      final pdf=File('${root.path}/collection-open.pdf')..writeAsStringSync('%PDF-1.4 opened');
      final bytes=pdf.readAsBytesSync();
      await db.update('documents',{'size_bytes':2097152,'is_favorite':1});
      await db.insert('smart_collections',{'id':'open-final','name':'AAA Open collection','query_text':'',
        'selection_mode':'manual_v2','included_ids_json':jsonEncode(['collection-open']),
        'excluded_ids_json':'[]','created_at':stamp,'updated_at':stamp});
      const native=MethodChannel('docsgrid/storage');
      final opened=<String>[];
      messenger.setMockMethodCallHandler(native,(call) async {
        if(call.method=='openPdf') {
          opened.add((call.arguments as Map)['uri'] as String);
          return true;
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(()=>messenger.setMockMethodCallHandler(native,null));
      await open(tester,const SmartCollectionsScreen());
      final tile=find.text('AAA Open collection');
      await tester.scrollUntilVisible(tile,300);
      await press(tester,tile);
      await waitFor(tester,find.text('Open policy.pdf'));
      expect(find.text('2.0 MB'),findsOneWidget);
      await press(tester,find.text('Open policy.pdf'));
      expect(opened,[pdf.uri.toString()]);
      expect((await db.query('documents')).single['last_opened_at'],isNotNull);
      expect(pdf.readAsBytesSync(),bytes);
      await disposeScreen(tester);
    });
  });



  group('Root application theme and real reminder navigation', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown':true});
    });
    Future<void> tick(WidgetTester tester,{int cycles=10}) async {
      for(var i=0;i<cycles;i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds:20)));
        await tester.pump(const Duration(milliseconds:50));
      }
    }
    Future<void> until(WidgetTester tester,Finder finder) async {
      for(var i=0;i<100 && finder.evaluate().length!=1;i++) {
        await tick(tester,cycles:1);
      }
      expect(finder,findsOneWidget);
    }
    Future<void> mountRoot(WidgetTester tester,Widget child) async {
      tester.view.physicalSize=const Size(800,1100);
      tester.view.devicePixelRatio=1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(child);
      await tick(tester);
    }
    for(final dark in [false,true]) {
      testWidgets('Root application restores saved theme, persists inverse, and reloads it after restart: $dark', (tester) async {
        SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown':true,'dark_mode':dark});
        final lock=AppLockController();
        addTearDown(lock.dispose);
        await mountRoot(tester,DocsGridApp(appLockController:lock));
        final toggle=find.byTooltip(dark?'Switch to light theme':'Switch to dark theme');
        await until(tester,toggle);
        expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,dark?ThemeMode.dark:ThemeMode.light);
        await tester.tap(toggle);
        await tick(tester);
        final prefs=await SharedPreferences.getInstance();
        expect(prefs.getBool('dark_mode'),!dark);
        expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,dark?ThemeMode.light:ThemeMode.dark);
        await disposeScreen(tester);
        await tester.pumpWidget(DocsGridApp(appLockController:lock));
        // Before SharedPreferences finishes loading, ThemeMode.system already
        // exposes the same toggle tooltip as light mode. Wait for the actual
        // restored mode, and still assert the exact persisted value.
        final restoredMode=dark?ThemeMode.light:ThemeMode.dark;
        for(var i=0;i<100 && tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode!=restoredMode;i++) {
          await tick(tester,cycles:1);
        }
        expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,restoredMode);
        await until(tester,find.byTooltip(dark?'Switch to dark theme':'Switch to light theme'));
        await disposeScreen(tester);
      });
    }

    for(final count in [1,10]) {
      testWidgets('Root reminder badge counts only due alerts and opens actual linked PDF: $count', (tester) async {
        await insertPdf('bell-policy','Bell policy');
        final original=File('${root.path}/bell-policy.pdf')..writeAsStringSync('%PDF-1.4 bell policy');
        final now=DateTime.now();
        Future<void> reminder(String id,{String? documentId,int days=-1,int enabled=1,String status='scheduled'}) async {
          final when=now.add(Duration(days:days)).toUtc().toIso8601String();
          await db.insert('reminders',{'id':id,'document_id':documentId,'title':id,
            'remind_at_utc':when,'timezone_id':'UTC','enabled':enabled,'status':status,
            'next_fire_at_utc':when,'created_at':stamp,'updated_at':stamp});
        }
        await reminder('Due policy',documentId:'bell-policy',days:-3);
        for(var i=1;i<count;i++) {
          await reminder('Due other $i');
        }
        await reminder('Future policy',days:10);
        await reminder('Disabled policy',enabled:0);
        await reminder('Completed policy',status:'completed');
        const storage=MethodChannel('docsgrid/storage');
        final calls=<MethodCall>[];
        messenger.setMockMethodCallHandler(storage,(call) async {
          calls.add(call);
          if(call.method=='consumeSharedPdfs') return <Object?>[];
          if(call.method=='openPdf') return true;
          throw MissingPluginException(call.method);
        });
        addTearDown(()=>messenger.setMockMethodCallHandler(storage,null));
        await mountRoot(tester,MaterialApp(home:DocsGridHome(darkMode:false,onDarkModeChanged:(_){})));
        final bell=find.byKey(const ValueKey('docsgrid-home-reminder-bell'));
        await until(tester,find.descendant(of:bell,matching:find.text(count>9?'9+':'1')));
        await tester.tap(bell);
        await until(tester,find.byKey(const ValueKey('reminder-inbox-Due policy')));
        await tester.tap(find.byKey(const ValueKey('reminder-inbox-Due policy')));
        for(var i=0;i<100 && !calls.any((c)=>c.method=='openPdf');i++) {
          await tick(tester,cycles:1);
        }
        expect(calls.singleWhere((c)=>c.method=='openPdf').arguments,{'uri':original.uri.toString()});
        expect((await db.query('documents')).single['last_opened_at'],isNotNull);
        expect(original.readAsStringSync(),'%PDF-1.4 bell policy');
        expect(await db.query('reminders'),hasLength(count+3));
        await disposeScreen(tester);
      });
    }
  });

  group('Root app and Home remaining user-visible paths', () {
    Future<void> tick(WidgetTester tester,{int cycles=8}) async {
      for(var i=0;i<cycles;i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds:20)));
        await tester.pump(const Duration(milliseconds:50));
      }
    }
    Future<void> awaitFinder(WidgetTester tester,Finder finder) async {
      for(var i=0;i<100 && finder.evaluate().length!=1;i++) {
        await tick(tester,cycles:1);
      }
      expect(finder,findsOneWidget);
    }
    Future<void> mount(WidgetTester tester,Widget child) async {
      tester.view.physicalSize=const Size(800,1100);
      tester.view.devicePixelRatio=1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home:child));
      await tick(tester);
    }
    for(final action in ['Later','Start fresh','dismiss']) {
      testWidgets('Non-Android recovery startup $action preserves retained library and records exact decision', (tester) async {
        final original=File('${root.path}/retained-recovery.pdf')..writeAsStringSync('%PDF-1.4 retained');
        await insertPdf('retained-recovery','Retained recovery');
        final before=await db.query('documents');
        SharedPreferences.setMockInitialValues({});
        const storage=MethodChannel('docsgrid/storage');
        messenger.setMockMethodCallHandler(storage,(call) async {
          if(call.method=='consumeSharedPdfs') return <Object?>[];
          throw MissingPluginException(call.method);
        });
        addTearDown(()=>messenger.setMockMethodCallHandler(storage,null));
        await mount(tester,DocsGridHome(darkMode:false,onDarkModeChanged:(_) {}));
        await awaitFinder(tester,find.text('Recover your DocsGrid data?'));
        if(action=='dismiss') {
          await tester.tapAt(const Offset(5,5));
        } else {
          await tester.tap(find.text(action));
        }
        await tick(tester,cycles:20);
        expect(find.text('Recover your DocsGrid data?'),findsNothing);
        final prefs=await SharedPreferences.getInstance();
        if(action=='Start fresh') {
          expect(prefs.getBool('docsgrid_restore_prompt_shown'),isTrue);
          expect(prefs.getString('docsgrid_restore_prompt_snoozed_until'),isNull);
        } else {
          expect(prefs.getBool('docsgrid_restore_prompt_shown'),isNot(true));
          final until=DateTime.parse(prefs.getString('docsgrid_restore_prompt_snoozed_until')!);
          final expected=action=='Later'?7:1;
          expect(until.difference(DateTime.now()).inHours,inInclusiveRange(expected*24-1,expected*24));
        }
        expect(await db.query('documents'),before);
        expect(original.readAsStringSync(),'%PDF-1.4 retained');
        await disposeScreen(tester);
      });
    }

    for(final recent in [false,true]) {
      testWidgets('Home ${recent?'recent':'starred'} library pagination retrieves second page without duplicates or missing records', (tester) async {
        for(var i=0;i<51;i++) {
          final id='paged-${i.toString().padLeft(2,'0')}';
          await insertPdf(id,'Paged policy ${i.toString().padLeft(2,'0')}');
          await db.update('documents',{'is_favorite':1,'last_opened_at':stamp},where:'id = ?',whereArgs:[id]);
        }
        await insertPdf('removed-page','Removed policy',deleted:true);
        await mount(tester,Scaffold(body:DocumentsScreen(favoritesOnly:!recent,recentOnly:recent)));
        await awaitFinder(tester,find.byKey(const ValueKey('paged-00')));
        final page2=find.byKey(const ValueKey('paged-50'));
        expect(page2,findsNothing);
        final scroll= tester.widget<SingleChildScrollView>(
          find.descendant(of:find.byType(DocumentsScreen),matching:find.byType(SingleChildScrollView)).first);
        final controller=scroll.controller!;
        for(var i=0;i<20 && page2.evaluate().isEmpty;i++) {
          controller.jumpTo(controller.position.maxScrollExtent);
          await tick(tester);
        }
        await awaitFinder(tester,page2);
        for(var i=0;i<51;i++) {
          expect(find.byKey(ValueKey('paged-${i.toString().padLeft(2,'0')}')),findsOneWidget);
        }
        expect(find.byKey(const ValueKey('removed-page')),findsNothing);
        expect(await db.query('documents'),hasLength(52));
        await disposeScreen(tester);
      });
    }

    testWidgets('Home starred action removes only selected favorite from list while keeping the real file', (tester) async {
      final original=File('${root.path}/favorite-final.pdf')..writeAsStringSync('%PDF-1.4 favorite');
      await insertPdf('favorite-final','Favorite final');
      await db.update('documents',{'is_favorite':1});
      await mount(tester,const Scaffold(body:DocumentsScreen(favoritesOnly:true)));
      await awaitFinder(tester,find.byTooltip('Actions for Favorite final'));
      await tap(tester,find.byTooltip('Actions for Favorite final'));
      await tap(tester,find.text('Remove from Star'));
      await awaitFinder(tester,find.text('No starred PDFs yet'));
      expect((await db.query('documents')).single['is_favorite'],0);
      expect(original.readAsStringSync(),'%PDF-1.4 favorite');
      await disposeScreen(tester);
    });
  });


  group('Closeout Home and root user-visible actions', () {
    const channel=MethodChannel('docsgrid/storage');
    late List<MethodCall> nativeCalls;
    setUp(() async {
      nativeCalls=[];
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown':true,
        for(final key in HomeSections.keys) HomeSections.prefix+key:key=='my_collections'||key=='quick_access'});
      await HomeSections.load();
      messenger.setMockMethodCallHandler(channel,(call) async {
        nativeCalls.add(call);
        if(call.method=='consumeSharedPdfs') return <Object?>[];
        if(call.method=='openPdf') return true;
        throw MissingPluginException(call.method);
      });
      addTearDown(()=>messenger.setMockMethodCallHandler(channel,null));
    });
    Future<void> frames(WidgetTester tester,{int count=10}) async {
      for(var i=0;i<count;i++) {
        await tester.runAsync(()=>Future<void>.delayed(const Duration(milliseconds:20)));
        await tester.pump(const Duration(milliseconds:50));
      }
    }
    Future<void> until(WidgetTester tester,bool Function() condition) async {
      for(var i=0;i<100&&!condition();i++) {
        await frames(tester,count:1);
      }
      expect(condition(),isTrue);
    }
    Future<void> visible(WidgetTester tester,Finder finder) => until(tester,()=>finder.evaluate().length==1);
    Future<void> press(WidgetTester tester,Finder finder) async {
      await visible(tester,finder);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await frames(tester);
    }
    Future<File> seed(String id,{bool favorite=true,bool missing=false,int bytes=100}) async {
      await insertPdf(id,'Closeout policy $id');
      await db.update('documents',{'is_favorite':favorite?1:0,'last_opened_at':stamp,'category_id':'insurance','size_bytes':bytes},where:'id = ?',whereArgs:[id]);
      final f=File('${root.path}/$id.pdf');
      if(missing) {if(f.existsSync())f.deleteSync();}
      else {f.writeAsStringSync('%PDF-1.4 $id');}
      return f;
    }
    Future<void> mount(WidgetTester tester,Widget screen) async {
      tester.view.physicalSize=const Size(800,1100);
      tester.view.devicePixelRatio=1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MaterialApp(home:screen));
      await frames(tester);
    }
    Future<void> rootHome(WidgetTester tester) =>
      mount(tester,DocsGridHome(darkMode:false,onDarkModeChanged:(_){}));
    Future<void> library(WidgetTester tester,{bool recent=false}) =>
      mount(tester,Scaffold(body:DocumentsScreen(favoritesOnly:!recent,recentOnly:recent)));
    Future<void> menu(WidgetTester tester,String id,String action) async {
      await press(tester,find.byTooltip('Actions for Closeout policy $id'));
      await press(tester,find.text(action));
    }

    for(final recent in [false,true]) {
      for(final action in ['Open','Details','Rename cancel','Share missing','Selection back','Toggle selection']) {
        testWidgets('Closeout ${recent?'Recent':'Starred'} real document action $action',(tester) async {
          final f=await seed('action',missing:action=='Share missing');
          final bytes=f.existsSync()?f.readAsBytesSync():<int>[];
          final before=await db.query('documents');
          await library(tester,recent:recent);
          final tile=find.byKey(const ValueKey('action'));
          await visible(tester,tile);
          if(action=='Open') {
            await press(tester,tile);
            await until(tester,()=>nativeCalls.any((c)=>c.method=='openPdf'));
            expect(nativeCalls.singleWhere((c)=>c.method=='openPdf').arguments,{'uri':f.uri.toString()});
            for (var i = 0; i < 100; i++) {
              if ((await db.query('documents')).single['last_opened_at'] != stamp) break;
              await frames(tester, count: 1);
            }
            final openedAt = (await db.query('documents')).single['last_opened_at'];
            expect(openedAt, isA<String>());
            expect(DateTime.parse(openedAt as String).isAfter(DateTime.parse(stamp)), isTrue);
          } else if(action=='Details') {
            await menu(tester,'action','Details');
            await visible(tester,find.byType(AlertDialog));
            expect(find.descendant(of:find.byType(AlertDialog),matching:find.text('Closeout policy action.pdf')),findsOneWidget);
            await press(tester,find.text('Close'));
          } else if(action=='Rename cancel') {
            await menu(tester,'action','Rename');
            await visible(tester,find.text('Rename PDF'));
            await tester.enterText(find.descendant(of:find.byType(AlertDialog),matching:find.byType(TextField)),'Do not persist');
            await press(tester,find.text('Cancel'));
            expect(await db.query('documents'),before);
          } else if(action=='Share missing') {
            await menu(tester,'action','Share PDF');
            await visible(tester,find.textContaining('Could not share PDF:'));
            expect(await db.query('documents'),before);
            expect(f.existsSync(),isFalse);
          } else {
            await tester.longPress(tile);
            await frames(tester);
            await visible(tester,find.byTooltip('Clear selection'));
            if(action=='Selection back') {
              await tester.binding.handlePopRoute();
              await frames(tester);
            } else {
              await press(tester,tile);
            }
            expect(find.byTooltip('Clear selection'),findsNothing);
            expect(await db.query('documents'),before);
          }
          expect((await db.query('documents')).single['id'],'action');
          expect(f.existsSync(), action != 'Share missing');
          if (action != 'Share missing') expect(f.readAsBytesSync(), bytes);
          await disposeScreen(tester);
        });
      }
    }
    for(final (key,screen) in [
      ('tour-settings-custom','HomeCustomisationScreen'),
      ('tour-settings-backup','DocumentToolsScreen'),
      ('tour-settings-storage','StorageInformationScreen'),
      ('tour-settings-lock','AppLockScreen'),
    ]) {
      testWidgets('Root settings route $key returns to Settings without altering library',(tester) async {
        final f=await seed('settings');
        final before=await db.query('documents');
        await rootHome(tester);
        await press(tester,find.byKey(const ValueKey('tour-settings')));
        final target=find.byKey(ValueKey(key));
        if(target.evaluate().isEmpty) {
          await tester.scrollUntilVisible(target,250,scrollable:find.byType(Scrollable).last);
        }
        await press(tester,target);
        await visible(tester,find.byWidgetPredicate((w)=>w.runtimeType.toString()==screen));
        await tester.binding.handlePopRoute();
        await frames(tester);
        await visible(tester,find.text('Settings'));
        expect(await db.query('documents'),before);
        expect(f.readAsStringSync(),'%PDF-1.4 settings');
        await disposeScreen(tester);
      });
    }
    for(final section in ['categories','tags','collections']) {
      testWidgets('Home organization long-press management route $section retains PDF',(tester) async {
        final f=await seed('organization');
        final before=await db.query('documents');
        await mount(tester,const Scaffold(body:DocumentsScreen()));
        final target=find.byKey(ValueKey('home-organize-$section'));
        await visible(tester,target);
        await tester.ensureVisible(target);
        await tester.longPress(target);
        await frames(tester);
        if(section=='collections') {
          await visible(tester,find.byType(SmartCollectionsScreen));
        } else {
          await visible(tester,find.byType(CategoriesScreen));
        }
        await tester.binding.handlePopRoute();
        await frames(tester);
        await visible(tester,target);
        expect(await db.query('documents'),before);
        expect(f.readAsStringSync(),'%PDF-1.4 organization');
        await disposeScreen(tester);
      });
    }
    for(final exists in [false,true]) {
      testWidgets('Live notification dispatch after root mount exact document exists=$exists',(tester) async {
        File? file;
        if(exists)file=await seed('live');
        await rootHome(tester);
        await visible(tester,find.byKey(const ValueKey('docsgrid-home-reminder-bell')));
        final callback=ReminderNotifications.onDocumentNotificationTap;
        expect(callback,isNotNull);
        callback!('live');
        if(exists) {
          await until(tester,()=>nativeCalls.any((c)=>c.method=='openPdf'));
          final source=file!;
          expect(nativeCalls.singleWhere((c)=>c.method=='openPdf').arguments,{'uri':source.uri.toString()});
          expect(source.readAsStringSync(),'%PDF-1.4 live');
        } else {
          await visible(tester,find.text('This reminder’s PDF is no longer in the library.'));
          expect(nativeCalls.where((c)=>c.method=='openPdf'),isEmpty);
          expect(await db.query('documents'),isEmpty);
        }
        await disposeScreen(tester);
      });
    }
    for(final action in ['manage','unlinked','complete','disable']) {
      testWidgets('Root reminder inbox $action refreshes actual badge and retained library',(tester) async {
        final f=await seed('inbox');
        final now=DateTime.now();
        final when=now.subtract(const Duration(days:1)).toUtc().toIso8601String();
        await db.insert('reminders',{'id':'closeout-due','title':'Closeout due',
          'document_id':action=='unlinked'?null:'inbox','remind_at_utc':when,'timezone_id':'UTC',
          'enabled':1,'status':'scheduled','next_fire_at_utc':when,'created_at':stamp,'updated_at':stamp});
        await rootHome(tester);
        final bell=find.byKey(const ValueKey('docsgrid-home-reminder-bell'));
        await visible(tester,find.descendant(of:bell,matching:find.text('1')));
        await press(tester,bell);
        final row=find.byKey(const ValueKey('reminder-inbox-closeout-due'));
        await visible(tester,row);
        if(action=='manage'||action=='unlinked') {
          await press(tester,action=='manage'?find.text('Manage all reminders'):row);
          await visible(tester,find.byType(RemindersScreen));
          await tester.binding.handlePopRoute();
          await frames(tester);
          expect((await db.query('reminders')).single['status'],'scheduled');
        } else {
          await press(tester,find.descendant(of:row,matching:find.byTooltip('Reminder actions')));
          await press(tester,find.text(action=='complete'?'Mark completed':'Disable'));
          for(var i=0;i<100;i++){
            if((await db.query('reminders')).single['enabled']==0)break;
            await frames(tester,count:1);
          }
          final savedReminder = (await db.query('reminders')).single;
          expect(savedReminder['enabled'], 0);
          expect(savedReminder['status'], action == 'complete' ? 'completed' : 'scheduled');
          if (action == 'complete') {
            expect(savedReminder['completed_at'], isNotNull);
          } else {
            expect(savedReminder['completed_at'], isNull);
          }
          await tester.binding.handlePopRoute();
          await frames(tester);
          expect(find.descendant(of:bell,matching:find.text('1')),findsNothing);
        }
        expect((await db.query('documents')).single['id'],'inbox');
        expect(f.readAsStringSync(),'%PDF-1.4 inbox');
        await disposeScreen(tester);
      });
    }
    for(final decision in ['time saved','time cancelled','database denied']) {
      testWidgets('Home real reminder date/time and durable-write result $decision',(tester) async {
        final f=await seed('reminder');
        await mount(tester,const Scaffold(body:DocumentsScreen()));
        await press(tester,find.byKey(const ValueKey('home-organize-categories')));
        await press(tester,find.text('View all'));
        await press(tester,find.byKey(const ValueKey('organization-folder-insurance')));
        await press(tester,find.byTooltip('Actions for Closeout policy reminder.pdf'));
        await press(tester,find.text('Add reminder'));
        await visible(tester,find.text('Add to reminder'));
        final dialog=find.byType(AlertDialog);
        if(decision!='database denied') {
          await press(tester,find.text('Date & time'));
          await visible(tester,find.byType(DatePickerDialog));
          await press(tester,find.descendant(of:find.byType(DatePickerDialog),matching:find.text('OK')));
          await visible(tester,find.byType(TimePickerDialog));
          await press(tester,find.descendant(of:find.byType(TimePickerDialog),matching:find.text(decision=='time saved'?'OK':'Cancel')));
          await visible(tester,find.text('Add to reminder'));
        }
        if(decision=='time cancelled') {
          await press(tester,find.descendant(of:dialog,matching:find.text('Cancel')));
          expect(await db.query('reminders'),isEmpty);
        } else {
          if(decision=='database denied') {
            await db.execute("CREATE TRIGGER closeout_reminder_denied BEFORE INSERT ON reminders BEGIN SELECT RAISE(ABORT, 'fixture denied'); END");
            addTearDown(()=>db.execute('DROP TRIGGER IF EXISTS closeout_reminder_denied'));
          }
          await press(tester,find.descendant(of:dialog,matching:find.text('Save')));
          if(decision=='database denied') {
            await visible(tester,find.textContaining('Could not save reminder:'));
            expect(await db.query('reminders'),isEmpty);
          } else {
            for(var i=0;i<100&&(await db.query('reminders')).isEmpty;i++) {
              await frames(tester,count:1);
            }
            final row=(await db.query('reminders')).single;
            expect(row['document_id'],'reminder');
            expect(DateTime.parse(row['remind_at_utc'] as String).isAfter(DateTime.now()),isTrue);
          }
        }
        await until(tester,()=>find.byType(LinearProgressIndicator).evaluate().isEmpty);
        expect(f.readAsStringSync(),'%PDF-1.4 reminder');
        await disposeScreen(tester);
      });
    }
    for(final invalid in ['non-map','missing path','missing file']) {
      testWidgets('Resume native share ignores invalid payload $invalid without phantom import',(tester) async {
        final f=await seed('resume');
        final before=await db.query('documents');
        var delivered=false;
        messenger.setMockMethodCallHandler(channel,(call) async {
          nativeCalls.add(call);
          if(call.method=='consumeSharedPdfs') {
            if(!delivered)return <Object?>[];
            if(invalid=='non-map')return <Object?>['invalid'];
            if(invalid=='missing path')return <Object?>[{'name':'Missing.pdf'}];
            return <Object?>[{'path':'${root.path}/not-present-closeout.pdf','name':'Missing.pdf'}];
          }
          throw MissingPluginException(call.method);
        });
        await rootHome(tester);
        await until(tester,()=>nativeCalls.any((c)=>c.method=='consumeSharedPdfs'));
        final callsBefore=nativeCalls.where((c)=>c.method=='consumeSharedPdfs').length;
        delivered=true;
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await until(tester,()=>nativeCalls.where((c)=>c.method=='consumeSharedPdfs').length>callsBefore);
        await frames(tester);
        expect(find.text('Save to DocsGrid'),findsNothing);
        expect(nativeCalls.where((c)=>c.method=='finishSharedPdf'),isEmpty);
        expect(await db.query('documents'),before);
        expect(f.readAsStringSync(),'%PDF-1.4 resume');
        await disposeScreen(tester);
      });
    }
    for(final (bytes,label) in [(1048576,'1.0 MB'),(536870912,'512.0 MB'),(1073741824,'1.0 GB')]) {
      testWidgets('Home stored document row formats size boundary $bytes',(tester) async {
        final f=await seed('size',bytes:bytes);
        await library(tester);
        final tile=find.byKey(const ValueKey('size'));
        await visible(tester,tile);
        expect(find.descendant(of:tile,matching:find.textContaining(label)),findsOneWidget);
        expect(f.readAsStringSync(),'%PDF-1.4 size');
        await disposeScreen(tester);
      });
    }
    for(final decision in ['cancel move','cancel folder creation']) {
      testWidgets('Home move dialog $decision preserves original folder and bytes',(tester) async {
        final f=await seed('move');
        final before=await db.query('documents');
        final foldersBefore=await db.query('folders');
        await library(tester);
        await menu(tester,'move','Move to folder');
        await visible(tester,find.text('Move PDF'));
        if(decision=='cancel folder creation') {
          await press(tester,find.text('Create folder'));
          await visible(tester,find.widgetWithText(FilledButton,'Create'));
          await tester.enterText(find.byType(TextField).last,'Do not create');
          await press(tester,find.descendant(of:find.byType(AlertDialog).last,matching:find.text('Cancel')));
        }
        await press(tester,find.descendant(of:find.byType(AlertDialog),matching:find.text('Cancel')));
        expect(await db.query('documents'),before);
        expect(await db.query('folders'),foldersBefore);
        expect(f.readAsStringSync(),'%PDF-1.4 move');
        await disposeScreen(tester);
      });
    }
    for(final selected in [false,true]) {
      testWidgets('Home tag selection toggles saved link exactly: initially selected=$selected',(tester) async {
        final f=await seed('tag');
        final tag=(await db.query('tags')).first;
        if(selected)await db.insert('document_tags',{'document_id':'tag','tag_id':tag['id']});
        await library(tester);
        await menu(tester,'tag','Edit tags');
        final tile=find.widgetWithText(CheckboxListTile,tag['name'] as String);
        await visible(tester,tile);
        expect(tester.widget<CheckboxListTile>(tile).value,selected);
        await press(tester,tile);
        await press(tester,find.text('Save tags'));
        for(var i=0;i<100;i++){
          final rows=await db.query('document_tags',where:'document_id = ?',whereArgs:['tag']);
          if(rows.length==(selected?0:1))break;
          await frames(tester,count:1);
        }
        final rows=await db.query('document_tags',where:'document_id = ?',whereArgs:['tag']);
        expect(rows.length,selected?0:1);
        if(!selected)expect(rows.single['tag_id'],tag['id']);
        expect(f.readAsStringSync(),'%PDF-1.4 tag');
        await disposeScreen(tester);
      });
    }
  });

}
