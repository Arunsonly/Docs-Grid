import 'dart:io';
import 'package:docs_grid/main.dart';
import 'dart:convert';
import 'support/audit_file_picker.dart';

import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/core/database/document_defaults.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/folders/presentation/folders_screen.dart';
import 'package:docs_grid/core/storage/storage_information_screen.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/documents/presentation/quick_access_card.dart';
import 'package:docs_grid/features/documents/presentation/profile_document_picker.dart';
import 'package:docs_grid/features/documents/presentation/documents_screen.dart';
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

}
