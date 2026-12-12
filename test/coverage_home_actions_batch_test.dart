import 'dart:io';
import 'dart:async';
import 'package:crypto/crypto.dart';
import 'package:docs_grid/features/documents/data/phone_star_repository.dart';
import 'package:docs_grid/features/documents/data/phone_portable_state.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:docs_grid/features/documents/presentation/phone_storage_browser_screen.dart';
import 'dart:convert';
import 'support/audit_file_picker.dart';

import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/core/database/document_defaults.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/documents/presentation/documents_screen.dart';
import 'package:docs_grid/features/documents/data/phone_recent_history.dart';
import 'package:docs_grid/features/documents/data/grid_recent_history.dart';
import 'package:docs_grid/features/documents/presentation/home_customisation_screen.dart';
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
    root = Directory(await (await Directory.systemTemp.createTemp('docsgrid_coverage_ui_')).resolveSymbolicLinks());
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

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await waitFor(tester, finder);
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
    // Allow real file/SQLite I/O to finish before asserting rendered results.
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  Future<void> disposeScreen(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }


  Future<void> home(WidgetTester tester, {bool phone = false, bool two = false, bool noPath = false, String gridId = 'policy'}) async {
    if (phone) {
      final first = {'uri': 'content://fixture/a', 'name': 'Phone policy.pdf',
        'referenceId': 'phone-a', 'sizeBytes': 100, 'openedAt': stamp,
        if (!noPath) 'folderPath': 'Download/Insurance'};
      final second = {'uri': 'content://fixture/b', 'name': 'Phone invoice.pdf',
        'referenceId': 'phone-b', 'sizeBytes': 200, 'openedAt': stamp};
      SharedPreferences.setMockInitialValues({
        PhoneRecentHistory.storageKey: [jsonEncode(first), if (two) jsonEncode(second)],
      });
    }
    await tester.runAsync(() async {
      for (final key in HomeSections.keys) {
        await HomeSections.setVisible(key, false);
      }
    });
    await open(tester, const Scaffold(body: DocumentsScreen()));
    final recent = find.byKey(const ValueKey('tour-recent'));
    await waitFor(tester, recent);
    if (phone) {
      await tap(tester, find.descendant(of: recent, matching: find.text('Phone')));
      await waitFor(tester, find.byKey(const ValueKey('phone-recent-content://fixture/a')));
    } else {
      await waitFor(tester, find.byKey(ValueKey('recent-$gridId')));
    }
  }

  Future<void> gridPolicy(WidgetTester tester) async {
    await insertPdf('policy', 'Policy');
    File('${root.path}/policy.pdf').writeAsStringSync('%PDF-1.4 policy');
    await home(tester);
  }
  Future<void> action(WidgetTester tester, String name, String action) async {
    await tap(tester, find.byTooltip('Actions for $name'));
    await tap(tester, find.text(action));
  }
  Future<void> leaveSelection(WidgetTester tester) async {
    final close = find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.close));
    if (close.evaluate().isNotEmpty) await tap(tester, close);
    await tap(tester, find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.arrow_back)));
    await waitFor(tester, find.byKey(const ValueKey('tour-recent')));
  }
  Future<void> settleIO(WidgetTester tester, bool Function() ready) async {
    for (var i = 0; i < 100 && !ready(); i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(ready(), isTrue);
  }
  const native = MethodChannel('docsgrid/storage');
  void mockNative(Future<Object?> Function(MethodCall) handler) {
    messenger.setMockMethodCallHandler(native, handler);
    addTearDown(() => messenger.setMockMethodCallHandler(native, null));
  }
  // Run the multi-store clear against a fresh widget-test fixture, before
  // other cases can leave queued native/storage work in the shared harness.
  testWidgets('Clear Recent removes activity but preserves the actual Grid PDF', (tester) async {
    // Establish both stores before mounting, using the same preference
    // fixture mechanism as the other Phone Recent widget tests.
    SharedPreferences.setMockInitialValues({
      PhoneRecentHistory.storageKey: [jsonEncode({
        'uri': 'content://fixture/clear', 'name': 'Clear.pdf', 'openedAt': stamp,
      })],
    });
    await insertPdf('policy', 'Policy');
    File('${root.path}/policy.pdf').writeAsStringSync('%PDF-1.4 policy');
    await db.update('documents', {'last_opened_at': stamp});
    await home(tester);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), isNotEmpty);
    final recent = find.byKey(const ValueKey('tour-recent'));
    await tap(tester, find.descendant(of: recent, matching: find.text('Phone')));
    await waitFor(tester, find.byKey(const ValueKey('phone-recent-content://fixture/clear')));
    await tap(tester, find.descendant(of: recent, matching: find.text('Grid')));
    await waitFor(tester, find.byKey(const ValueKey('recent-policy')));
    await tap(tester, find.byTooltip('Recent options'));
    final clearItem = find.text('Clear Recent');
    await waitFor(tester, clearItem);
    await tester.ensureVisible(clearItem);
    await tester.tap(clearItem);
    // Observe each frame instead of jumping past a failure Snackbar. The
    // clear action crosses the preferences queue and a SQLite transaction.
    final failure = find.textContaining('Could not clear Recent:');
    final emptyGrid = find.text('No recent Grid PDFs');
    for (var i = 0; i < 200; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (failure.evaluate().isNotEmpty) {
        break;
      }
      if (prefs.getString(GridRecentHistory.clearedAtKey) != null &&
          emptyGrid.evaluate().length == 1) {
        break;
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    }
    final errorText = failure.evaluate().map((e) => (e.widget as Text).data).join('; ');
    expect(failure, findsNothing, reason: errorText);
    expect(prefs.getString(GridRecentHistory.clearedAtKey), isNotNull,
        reason: 'Clear did not persist the Grid cutoff; Phone Recent: '
            '${prefs.getStringList(PhoneRecentHistory.storageKey)}');
    expect(emptyGrid, findsOneWidget);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), isNull);
    final row = (await db.query('documents')).single;
    expect(row['id'], 'policy');
    expect(row['last_opened_at'], isNull);
    expect(row['deleted_at'], isNull);
    final history = await db.query('history', where: 'document_id = ? AND action = ?',
        whereArgs: ['policy', 'recent_cleared']);
    expect(history, hasLength(1));
    expect(File(row['storage_uri'] as String).readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid details opens metadata without changing bytes or identity', (tester) async {
    await gridPolicy(tester);
    final before = await db.query('documents');
    await action(tester, 'Policy', 'Details');
    await waitFor(tester, find.text('Full PDF name'));
    await tap(tester, find.text('Close'));
    expect(await db.query('documents'), before);
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid rename cancellation leaves stable metadata and physical name', (tester) async {
    await gridPolicy(tester);
    await action(tester, 'Policy', 'Rename');
    await waitFor(tester, find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, 'Different');
    await tap(tester, find.text('Cancel'));
    expect((await db.query('documents')).single['name'], 'Policy');
    expect(File('${root.path}/policy.pdf').existsSync(), isTrue);
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid rename validates empty name and keeps source', (tester) async {
    await gridPolicy(tester);
    await action(tester, 'Policy', 'Rename');
    await waitFor(tester, find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, ' ');
    await tap(tester, find.text('Save'));
    expect((await db.query('documents')).single['name'], 'Policy');
    expect(File('${root.path}/policy.pdf').readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid rename successful changes display and verified file locator', (tester) async {
    await gridPolicy(tester);
    await action(tester, 'Policy', 'Rename');
    await waitFor(tester, find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, 'Renewed policy');
    await tap(tester, find.text('Save'));
    await waitFor(tester, find.text('Renewed policy.pdf'));
    final row = (await db.query('documents')).single;
    expect(row['id'], 'policy');
    expect(File(row['storage_uri'] as String).readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid star action saves favorite without duplicating row', (tester) async {
    await gridPolicy(tester);
    await action(tester, 'Policy', 'Add to Star');
    expect((await db.query('documents')).single['is_favorite'], 1);
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid category menu cancel leaves saved category unchanged', (tester) async {
    await gridPolicy(tester);
    await action(tester, 'Policy', 'Set category');
    await waitFor(tester, find.text('Choose category'));
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect((await db.query('documents')).single['category_id'], isNull);
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid tags save records a chosen tag on original identity', (tester) async {
    await gridPolicy(tester);
    await action(tester, 'Policy', 'Edit tags');
    await waitFor(tester, find.text('Document tags'));
    final important = find.widgetWithText(CheckboxListTile, 'Important');
    await tester.scrollUntilVisible(important, 120, scrollable: find.descendant(of: find.byType(BottomSheet), matching: find.byType(Scrollable)));
    await tap(tester, important);
    await tap(tester, find.text('Save tags'));
    expect((await db.query('document_tags')).single['document_id'], 'policy');
    expect((await db.query('document_tags')).single['tag_id'], DocumentDefaults.tagId('Important'));
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid trash cancel leaves file and active identity', (tester) async {
    await gridPolicy(tester);
    await action(tester, 'Policy', 'Move to Recycle Bin');
    await tap(tester, find.text('Cancel'));
    expect((await db.query('documents')).single['deleted_at'], isNull);
    expect(File('${root.path}/policy.pdf').existsSync(), isTrue);
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid trash confirm retains PDF bytes in recoverable record', (tester) async {
    await gridPolicy(tester);
    await action(tester, 'Policy', 'Move to Recycle Bin');
    await tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move')));
    await settleIO(tester, () => find.byKey(const ValueKey('recent-policy')).evaluate().isEmpty);
    expect((await db.query('documents')).single['deleted_at'], isNotNull);
    expect(File('${root.path}/policy.pdf').readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid move dialog can create nested destination without moving cancelled document', (tester) async {
    await gridPolicy(tester);
    await action(tester, 'Policy', 'Move to folder');
    await tap(tester, find.text('Create folder'));
    await waitFor(tester, find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, 'Renewals');
    await tap(tester, find.text('Create'));
    await waitFor(tester, find.text('Renewals'));
    await tap(tester, find.text('Cancel'));
    expect((await db.query('documents')).single['folder_id'], isNull);
    expect((await db.query('folders')).single['name'], 'Renewals');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid bulk selection toggles two items without changing documents', (tester) async {
    await insertPdf('policy', 'Policy');
    await insertPdf('other', 'Invoice');
    await home(tester);
    await tester.longPress(find.byKey(const ValueKey('recent-policy')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Invoice.pdf'));
    expect(find.text('2 selected'), findsOneWidget);
    await tap(tester, find.text('Invoice.pdf'));
    expect(find.text('1 selected'), findsOneWidget);
    await tap(tester, find.text('Select all'));
    expect(find.text('2 selected'), findsOneWidget);
    await tap(tester, find.text('Select all'));
    await leaveSelection(tester);
    expect(await db.query('documents'), hasLength(2));
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid bulk move cancellation preserves selection source', (tester) async {
    await gridPolicy(tester);
    await tester.longPress(find.byKey(const ValueKey('recent-policy')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Move'));
    await waitFor(tester, find.text('Move selected PDFs to'));
    expect(find.byKey(const ValueKey('grid-confirm-destination')), findsOneWidget);
    // This destination picker is a modal sheet, not a Cancel-button dialog.
    // Dismiss it via the platform back action without confirming a destination.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Move selected PDFs to'), findsNothing);
    final row = (await db.query('documents')).single;
    expect(row['id'], 'policy');
    expect(row['folder_id'], isNull);
    expect(File('${root.path}/policy.pdf').readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent missing path dialog does not invent a location', (tester) async {
    await home(tester, phone: true, noPath: true);
    await action(tester, 'Phone policy.pdf', 'File Location');
    expect(find.text('Folder location unavailable for Phone policy.pdf.'), findsOneWidget);
    expect(find.text('Open folder'), findsNothing);
    await tap(tester, find.text('Close'));
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent rename cancellation never invokes native rename', (tester) async {
    final calls = <String>[];
    mockNative((call) async { calls.add(call.method); throw MissingPluginException(call.method); });
    await home(tester, phone: true);
    await action(tester, 'Phone policy.pdf', 'Rename');
    await waitFor(tester, find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, 'New name');
    await tap(tester, find.text('Cancel'));
    expect(calls, isNot(contains('renamePdf')));
    expect(find.text('Phone policy.pdf'), findsOneWidget);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent rejects unsafe path in rename without native write', (tester) async {
    final calls = <String>[];
    mockNative((call) async { calls.add(call.method); throw MissingPluginException(call.method); });
    await home(tester, phone: true);
    await action(tester, 'Phone policy.pdf', 'Rename');
    await waitFor(tester, find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, '../unsafe');
    await tap(tester, find.text('Rename'));
    await waitFor(tester, find.text('Enter a valid file name.'));
    expect(calls, isNot(contains('renamePdf')));
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent native rename failure preserves shortcut and shows diagnostic', (tester) async {
    mockNative((call) async { if (call.method == 'renamePdf') throw PlatformException(code: 'DENIED'); throw MissingPluginException(call.method); });
    await home(tester, phone: true);
    await action(tester, 'Phone policy.pdf', 'Rename');
    await waitFor(tester, find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, 'New name');
    await tap(tester, find.text('Rename'));
    await waitFor(tester, find.textContaining('Could not rename PDF:'));
    expect(find.text('Phone policy.pdf'), findsOneWidget);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent move to Grid cancellation never imports or deletes', (tester) async {
    final calls = <String>[];
    mockNative((call) async { calls.add(call.method); throw MissingPluginException(call.method); });
    await home(tester, phone: true);
    await action(tester, 'Phone policy.pdf', 'Move to Grid');
    await waitFor(tester, find.text('Move PDF to Grid'));
    await tap(tester, find.text('Cancel'));
    expect(await db.query('documents'), isEmpty);
    expect(calls, isNot(contains('deletePdf')));
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent delete cancellation preserves provider reference', (tester) async {
    final calls = <String>[];
    mockNative((call) async { calls.add(call.method); throw MissingPluginException(call.method); });
    await home(tester, phone: true);
    await action(tester, 'Phone policy.pdf', 'Delete');
    await tap(tester, find.text('Cancel'));
    expect(find.text('Phone policy.pdf'), findsOneWidget);
    expect(calls, isNot(contains('deletePdf')));
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent selection move directs user to safe folder browser', (tester) async {
    await home(tester, phone: true, two: true);
    await tester.longPress(find.byKey(const ValueKey('phone-recent-content://fixture/a')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Move'));
    expect(find.text('Use the Phone folder browser for file-management actions.'), findsOneWidget);
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent selection copy directs user to safe folder browser', (tester) async {
    await home(tester, phone: true, two: true);
    await tester.longPress(find.byKey(const ValueKey('phone-recent-content://fixture/a')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Copy'));
    expect(find.text('Use the Phone folder browser for file-management actions.'), findsOneWidget);
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent selection more directs user to safe folder browser', (tester) async {
    await home(tester, phone: true, two: true);
    await tester.longPress(find.byKey(const ValueKey('phone-recent-content://fixture/a')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('More'));
    expect(find.text('Use the Phone folder browser for file-management actions.'), findsOneWidget);
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent selection selects all and clears without modifying source shortcuts', (tester) async {
    await home(tester, phone: true, two: true);
    await tester.longPress(find.byKey(const ValueKey('phone-recent-content://fixture/a')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Select all'));
    expect(find.text('2 selected'), findsOneWidget);
    await tap(tester, find.text('Select all'));
    expect(find.text('2 selected'), findsNothing);
    await leaveSelection(tester);
    expect((await SharedPreferences.getInstance()).getStringList(PhoneRecentHistory.storageKey), hasLength(2));
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent selection toggles an individual checkbox then cancels', (tester) async {
    await home(tester, phone: true, two: true);
    await tester.longPress(find.byKey(const ValueKey('phone-recent-content://fixture/a')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Phone invoice.pdf'));
    expect(find.text('2 selected'), findsOneWidget);
    await tap(tester, find.text('Phone invoice.pdf'));
    expect(find.text('1 selected'), findsOneWidget);
    await tap(tester, find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.close)));
    await leaveSelection(tester);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent selection delete cancellation keeps selected items and no Grid copy', (tester) async {
    await home(tester, phone: true, two: true);
    await tester.longPress(find.byKey(const ValueKey('phone-recent-content://fixture/a')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Select all'));
    await tap(tester, find.text('Delete'));
    await tap(tester, find.text('Cancel'));
    expect(find.text('2 selected'), findsOneWidget);
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent failed native open preserves original saved reference', (tester) async {
    mockNative((call) async { if (call.method == 'openPdf') return false; throw MissingPluginException(call.method); });
    await home(tester, phone: true);
    await tap(tester, find.byKey(const ValueKey('phone-recent-content://fixture/a')));
    await waitFor(tester, find.textContaining('Could not open Phone policy.pdf'));
    expect((await SharedPreferences.getInstance()).getStringList(PhoneRecentHistory.storageKey), hasLength(1));
    await disposeScreen(tester);
  });


  testWidgets('Recent Grid unstar preserves file and document identity', (tester) async {
    await insertPdf('policy', 'Policy');
    await db.update('documents', {'is_favorite': 1}, where: 'id = ?', whereArgs: ['policy']);
    File('${root.path}/policy.pdf').writeAsStringSync('%PDF-1.4 policy');
    await home(tester);
    await action(tester, 'Policy', 'Remove from Star');
    final row = (await db.query('documents')).single;
    expect(row['id'], 'policy');
    expect(row['is_favorite'], 0);
    expect(File(row['storage_uri'] as String).readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid failed native open does not mark PDF opened', (tester) async {
    final openedUris = <String>[];
    mockNative((call) async {
      if (call.method == 'openPdf') {
        openedUris.add(call.arguments['uri'] as String);
        return false;
      }
      throw MissingPluginException(call.method);
    });
    await gridPolicy(tester);
    await tap(tester, find.byKey(const ValueKey('recent-policy')));
    await waitFor(tester, find.textContaining('Could not open PDF:'));
    expect(openedUris, [Uri.file('${root.path}/policy.pdf').toString()]);
    expect((await db.query('documents')).single['last_opened_at'], isNull);
    expect(File('${root.path}/policy.pdf').readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid native open success records activity without changing PDF bytes', (tester) async {
    final openedUris = <String>[];
    mockNative((call) async {
      if (call.method == 'openPdf') {
        openedUris.add(call.arguments['uri'] as String);
        return true;
      }
      throw MissingPluginException(call.method);
    });
    await gridPolicy(tester);
    await tap(tester, find.byKey(const ValueKey('recent-policy')));
    final row = (await db.query('documents')).single;
    expect(openedUris, [Uri.file('${root.path}/policy.pdf').toString()]);
    expect(row['last_opened_at'], isNotNull);
    expect(row['id'], 'policy');
    expect(File(row['storage_uri'] as String).readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid bulk delete cancellation preserves selected source', (tester) async {
    await gridPolicy(tester);
    await tester.longPress(find.byKey(const ValueKey('recent-policy')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Delete'));
    await waitFor(tester, find.text('Move 1 file to recycle bin?'));
    await tap(tester, find.text('Cancel'));
    expect(find.text('1 selected'), findsOneWidget);
    expect((await db.query('documents')).single['deleted_at'], isNull);
    expect(File('${root.path}/policy.pdf').readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid bulk delete confirmation retains archived PDF bytes', (tester) async {
    // This operation must have a fresh resource identity: preceding widget
    // cases can still be releasing OS locks for their own fixture PDF.
    await insertPdf('bulk-policy', 'Policy');
    File('${root.path}/bulk-policy.pdf').writeAsStringSync('%PDF-1.4 bulk policy');
    await home(tester, gridId: 'bulk-policy');
    await tester.longPress(find.byKey(const ValueKey('recent-bulk-policy')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Delete'));
    await tap(tester, find.text('Move to recycle bin'));
    // The bulk path acquires two durable file locks and reconciles reminders.
    // Allow the real I/O and resulting UI transition to finish, and fail with
    // the actual diagnostic if the production operation reports an error.
    final homeCard = find.byKey(const ValueKey('tour-recent'));
    final failure = find.textContaining('Delete failed:');
    for (var i = 0; i < 200 && homeCard.evaluate().isEmpty &&
        failure.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    final row = (await db.query('documents')).single;
    final journal = await db.query('file_operation_journal',
        where: 'kind = ?', whereArgs: ['bulk-trash-pdfs']);
    expect(failure, findsNothing, reason: 'Bulk trash error; journal: $journal');
    expect(row['id'], 'bulk-policy');
    expect(row['deleted_at'], isNotNull, reason: 'Bulk trash did not commit: $journal');
    expect(journal, isNotEmpty);
    expect(journal.last['state'], 'completed');
    expect(homeCard, findsOneWidget, reason: 'Bulk trash committed but selection route stayed open');
    expect(File(row['storage_uri'] as String).readAsStringSync(), '%PDF-1.4 bulk policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid bulk copy creates distinct verified PDF and keeps source', (tester) async {
    await gridPolicy(tester);
    await tester.longPress(find.byKey(const ValueKey('recent-policy')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Copy'));
    await waitFor(tester, find.byKey(const ValueKey('tour-recent')));
    final rows = await db.query('documents');
    expect(rows, hasLength(2));
    final original = rows.singleWhere((row) => row['id'] == 'policy');
    final copy = rows.singleWhere((row) => row['id'] != 'policy');
    expect(copy['name'], 'Policy copy');
    expect(copy['storage_uri'], isNot(original['storage_uri']));
    expect(File(copy['storage_uri'] as String).readAsStringSync(), '%PDF-1.4 policy');
    expect(File(original['storage_uri'] as String).readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent Grid bulk copy missing source leaves original metadata intact', (tester) async {
    await gridPolicy(tester);
    File('${root.path}/policy.pdf').deleteSync();
    await tester.longPress(find.byKey(const ValueKey('recent-policy')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Copy'));
    await waitFor(tester, find.byKey(const ValueKey('tour-recent')));
    final row = (await db.query('documents')).single;
    expect(row['id'], 'policy');
    expect(row['storage_uri'], '${root.path}/policy.pdf');
    expect(row['deleted_at'], isNull);
    expect(File('${root.path}/policy.pdf').existsSync(), isFalse);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent known folder location displays actual saved path', (tester) async {
    await home(tester, phone: true);
    await action(tester, 'Phone policy.pdf', 'File Location');
    expect(find.text('Download/Insurance'), findsOneWidget);
    expect(find.text('Open folder'), findsOneWidget);
    await tap(tester, find.text('Close'));
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent details retains provider URI and saved reference', (tester) async {
    await home(tester, phone: true);
    final prefs = await SharedPreferences.getInstance();
    final before = prefs.getStringList(PhoneRecentHistory.storageKey);
    await action(tester, 'Phone policy.pdf', 'Details');
    await waitFor(tester, find.text('Full PDF name'));
    expect(find.text('Phone Storage'), findsWidgets);
    expect(find.text('Download/Insurance/Phone policy.pdf'), findsOneWidget);
    await tap(tester, find.text('Close'));
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), before);
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent share staging denial preserves provider shortcut', (tester) async {
    final calls = <String>[];
    mockNative((call) async {
      calls.add(call.method);
      if (call.method == 'copyPdfToPath') {
        throw PlatformException(code: 'PERMISSION_DENIED');
      }
      throw MissingPluginException(call.method);
    });
    await home(tester, phone: true);
    final prefs = await SharedPreferences.getInstance();
    final before = prefs.getStringList(PhoneRecentHistory.storageKey);
    await action(tester, 'Phone policy.pdf', 'Share PDF');
    await waitFor(tester, find.textContaining('Could not share PDF:'));
    expect(calls, contains('copyPdfToPath'));
    expect(calls, isNot(contains('deletePdf')));
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), before);
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });


  testWidgets('Phone Recent physical move refuses missing storage grants without touching original', (tester) async {
    await home(tester, phone: true);
    final prefs = await SharedPreferences.getInstance();
    final before = prefs.getStringList(PhoneRecentHistory.storageKey);
    await action(tester, 'Phone policy.pdf', 'Move');
    await waitFor(tester, find.text('No accessible Phone folders. Check storage access in Settings.'));
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), before);
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent confirmed recycle refuses an unknown original folder', (tester) async {
    await home(tester, phone: true);
    final prefs = await SharedPreferences.getInstance();
    final before = prefs.getStringList(PhoneRecentHistory.storageKey);
    await action(tester, 'Phone policy.pdf', 'Delete');
    await tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
    await waitFor(tester, find.textContaining('Could not safely move PDF to Recycle Bin.'));
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), before);
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent rename success preserves reference identity and updates native URI', (tester) async {
    mockNative((call) async {
      if (call.method == 'renamePdf') {
        expect(call.arguments, {'uri':'content://fixture/a','name':'Renewed.pdf'});
        return 'content://fixture/renamed';
      }
      throw MissingPluginException(call.method);
    });
    await home(tester, phone: true);
    await action(tester, 'Phone policy.pdf', 'Rename');
    await tester.enterText(find.byType(TextField).last, 'Renewed');
    await tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Rename')));
    final prefs = await SharedPreferences.getInstance();
    for (var i = 0; i < 100; i++) {
      final current = prefs.getStringList(PhoneRecentHistory.storageKey) ?? [];
      if (current.any((row) => row.contains('content://fixture/renamed'))) break;
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    final row = jsonDecode(prefs.getStringList(PhoneRecentHistory.storageKey)!.single) as Map;
    expect(row['uri'], 'content://fixture/renamed');
    expect(row['name'], 'Renewed.pdf');
    expect(row['referenceId'], 'phone-a');
    expect(await db.query('documents'), isEmpty);
    await disposeScreen(tester);
  });


  testWidgets('Recent menu switches to starred Grid and returns without modifying documents', (tester) async {
    await gridPolicy(tester);
    final before = await db.query('documents');
    await tap(tester, find.byTooltip('Recent options'));
    await tap(tester, find.text('Starred'));
    await waitFor(tester, find.byTooltip('Starred options'));
    // Starred has its own filter, initially Phone, independent of Recent.
    await tap(tester, find.descendant(of: find.byKey(const ValueKey('tour-recent')), matching: find.text('Grid')));
    await waitFor(tester, find.text('No starred Grid PDFs'));
    await tap(tester, find.byTooltip('Starred options'));
    await tap(tester, find.text('Refresh Starred'));
    await waitFor(tester, find.text('No starred Grid PDFs'));
    await tap(tester, find.byTooltip('Starred options'));
    await tap(tester, find.text('Recent'));
    await waitFor(tester, find.byKey(const ValueKey('recent-policy')));
    expect(await db.query('documents'), before);
    await disposeScreen(tester);
  });

  testWidgets('Phone Recent confirmed Grid move with inaccessible source keeps original shortcut', (tester) async {
    final calls = <String>[];
    mockNative((call) async {
      calls.add(call.method);
      throw PlatformException(code: 'DENIED');
    });
    await home(tester, phone: true);
    final prefs = await SharedPreferences.getInstance();
    final before = prefs.getStringList(PhoneRecentHistory.storageKey);
    await action(tester, 'Phone policy.pdf', 'Move to Grid');
    await waitFor(tester, find.text('Move PDF to Grid'));
    await tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(FilledButton, 'Move')));
    await waitFor(tester, find.byKey(const ValueKey('phone-recent-content://fixture/a')));
    expect(await db.query('documents'), isEmpty);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), before);
    expect(calls, isNot(contains('deletePdf')));
    await disposeScreen(tester);
  });


  testWidgets('Recent share failure retains document identity when original PDF is unavailable', (tester) async {
    await gridPolicy(tester);
    File('${root.path}/policy.pdf').deleteSync();
    final before = await db.query('documents');
    await action(tester, 'Policy', 'Share PDF');
    await waitFor(tester, find.textContaining('Could not share PDF:'));
    expect(await db.query('documents'), before);
    expect(File('${root.path}/policy.pdf').existsSync(), isFalse);
    await disposeScreen(tester);
  });

  testWidgets('Recent selection More rename cancellation leaves saved bytes and name', (tester) async {
    await gridPolicy(tester);
    final before = await db.query('documents');
    await tester.longPress(find.byKey(const ValueKey('recent-policy')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('More'));
    await tap(tester, find.text('Rename'));
    await waitFor(tester, find.byType(TextField).last);
    await tester.enterText(find.byType(TextField).last, 'Cancelled rename');
    await tap(tester, find.text('Cancel'));
    expect(await db.query('documents'), before);
    expect(File('${root.path}/policy.pdf').readAsStringSync(), '%PDF-1.4 policy');
    await disposeScreen(tester);
  });

  testWidgets('Recent multiple selection cannot rename several PDFs as one', (tester) async {
    await insertPdf('policy', 'Policy');
    await insertPdf('invoice', 'Invoice');
    File('${root.path}/policy.pdf').writeAsStringSync('%PDF-1.4 policy');
    File('${root.path}/invoice.pdf').writeAsStringSync('%PDF-1.4 invoice');
    await home(tester);
    final before = await db.query('documents');
    await tester.longPress(find.byKey(const ValueKey('recent-policy')));
    await tester.pumpAndSettle();
    await waitFor(tester, find.text('1 selected'));
    await tap(tester, find.text('Select all'));
    await waitFor(tester, find.text('2 selected'));
    await tap(tester, find.text('More'));
    await tap(tester, find.text('Rename'));
    expect(find.text('Rename PDF'), findsNothing);
    expect(await db.query('documents'), before);
    expect(File('${root.path}/policy.pdf').readAsStringSync(), '%PDF-1.4 policy');
    expect(File('${root.path}/invoice.pdf').readAsStringSync(), '%PDF-1.4 invoice');
    await disposeScreen(tester);
  });



  group('Pending Home Grid document action paths', () {
    Future<void> favoriteFixture(String id, String name) async {
      await insertPdf(id, name);
      await db.update('documents', {'is_favorite': 1}, where: 'id = ?', whereArgs: [id]);
    }

    Future<void> waitForRows(WidgetTester tester, Future<bool> Function() ready) async {
      for (var i = 0; i < 100; i++) {
        if (await ready()) {
          return;
        }
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(await ready(), isTrue, reason: 'Durable Home action did not reach expected database state');
    }

    testWidgets('Home Grid Relink cancellation preserves missing PDF record and metadata', (tester) async {
      await favoriteFixture('home-relink-cancel', 'Relink candidate');
      await db.update('documents', {'storage_uri': 'missing://home-relink-cancel'});
      final before = await db.query('documents');
      final picker = AuditFilePicker.install([]);
      await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
      await waitFor(tester, find.byKey(const ValueKey('home-relink-cancel')));
      await action(tester, 'Relink candidate', 'Relink PDF');
      expect(picker.requests.single, ['pdf']);
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('Home Grid Relink verifies picked PDF before changing the missing record', (tester) async {
      await favoriteFixture('home-relink-success', 'Relink verified');
      await db.update('documents', {'storage_uri': 'missing://home-relink-success'});
      final source = File('${root.path}/home-picked-relink.pdf')
          ..writeAsStringSync('%PDF-1.4 home relink');
      final bytes = source.readAsBytesSync();
      AuditFilePicker.install([AuditPickedFile.local(source, 'Replacement.pdf')]);
      await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
      await waitFor(tester, find.byKey(const ValueKey('home-relink-success')));
      await action(tester, 'Relink verified', 'Relink PDF');
      await waitForRows(tester, () async =>
          (await db.query('documents')).single['storage_uri'] != 'missing://home-relink-success');
      final row = (await db.query('documents')).single;
      expect(row['id'], 'home-relink-success');
      expect(row['is_favorite'], 1);
      expect(File(row['storage_uri'] as String).readAsBytesSync(), bytes);
      expect(source.readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    testWidgets('Home Grid Relink invalid selected file reports failure and keeps missing locator', (tester) async {
      await favoriteFixture('home-relink-invalid', 'Relink invalid');
      await db.update('documents', {'storage_uri': 'missing://home-relink-invalid'});
      final before = await db.query('documents');
      final source = File('${root.path}/home-picked-invalid.pdf')..writeAsStringSync('not PDF');
      AuditFilePicker.install([AuditPickedFile.local(source, 'Invalid.pdf')]);
      await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
      await waitFor(tester, find.byKey(const ValueKey('home-relink-invalid')));
      await action(tester, 'Relink invalid', 'Relink PDF');
      await waitFor(tester, find.textContaining('PDF recovery failed:'));
      expect(await db.query('documents'), before);
      expect(source.readAsStringSync(), 'not PDF');
      await disposeScreen(tester);
    });

    testWidgets('Home Grid bulk share failure clears selection but preserves all records', (tester) async {
      await favoriteFixture('home-share-missing', 'Share missing');
      final before = await db.query('documents');
      await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
      final tile = find.byKey(const ValueKey('home-share-missing'));
      await waitFor(tester, tile);
      await tester.longPress(tile);
      await tester.pumpAndSettle();
      await waitFor(tester, find.byTooltip('Share selected'));
      await tap(tester, find.byTooltip('Share selected'));
      await waitFor(tester, find.textContaining('Could not share selected PDFs:'));
      expect(await db.query('documents'), before);
      expect(find.byTooltip('Clear selection'), findsNothing);
      await disposeScreen(tester);
    });

    testWidgets('Home Grid bulk move cancellation preserves folder and selection source', (tester) async {
      await favoriteFixture('home-bulk-cancel', 'Keep original');
      await db.insert('folders', {'id': 'home-move-dest', 'name': 'Destination',
        'created_at': stamp, 'updated_at': stamp});
      final before = await db.query('documents');
      await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
      final tile = find.byKey(const ValueKey('home-bulk-cancel'));
      await waitFor(tester, tile);
      await tester.longPress(tile);
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('Move selected'));
      await waitFor(tester, find.text('Move selected PDFs to'));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Move selected PDFs to'), findsNothing);
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });

    testWidgets('Home Grid bulk move keeps same identity and PDF contents in chosen folder', (tester) async {
      await favoriteFixture('home-bulk-move', 'Moved policy');
      await db.insert('folders', {'id': 'home-bulk-dest', 'name': 'Home destination',
        'created_at': stamp, 'updated_at': stamp});
      final source = File('${root.path}/home-bulk-move.pdf')
          ..writeAsStringSync('%PDF-1.4 home move');
      final bytes = source.readAsBytesSync();
      await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
      final tile = find.byKey(const ValueKey('home-bulk-move'));
      await waitFor(tester, tile);
      await tester.longPress(tile);
      await tester.pumpAndSettle();
      await tap(tester, find.byTooltip('Move selected'));
      await waitFor(tester, find.byKey(const ValueKey('grid-destination-home-bulk-dest')));
      await tap(tester, find.byKey(const ValueKey('grid-destination-home-bulk-dest')));
      await tap(tester, find.byKey(const ValueKey('grid-confirm-destination')));
      await waitForRows(tester, () async =>
          (await db.query('documents')).single['folder_id'] == 'home-bulk-dest');
      final row = (await db.query('documents')).single;
      expect(row['id'], 'home-bulk-move');
      expect(row['is_favorite'], 1);
      expect(File(row['storage_uri'] as String).readAsBytesSync(), bytes);
      await disposeScreen(tester);
    });

    testWidgets('Home Grid Document Details does not alter size, favorite, or stable ID', (tester) async {
      await favoriteFixture('home-details', 'Details candidate');
      final before = await db.query('documents');
      await open(tester, const Scaffold(body: DocumentsScreen(favoritesOnly: true)));
      await waitFor(tester, find.byKey(const ValueKey('home-details')));
      await action(tester, 'Details candidate', 'Details');
      await waitFor(tester, find.text('Full PDF name'));
      await tap(tester, find.text('Close'));
      expect(await db.query('documents'), before);
      await disposeScreen(tester);
    });
  });



  group('Phone index end-to-end native-channel orchestration', () {
    late String primary;
    const one = 'content://media/external_primary/file/1';
    const two = 'content://media/external_primary/file/2';
    const cloud = 'content://fixture/cloud';
    const cacheKey = 'docsgrid_phone_storage_index_v1';
    late StreamController<StorageChangeNotice> notices;
    late StorageLocationService android;
    late List<Map<String, Object?>> rows;
    late List<Map<String, String>> roots;
    late Map<String, Object?> tokens;
    late Map<String, Object?> delta;
    late List<MethodCall> calls;
    late Map<String, List<Map<String, Object?>>> tree;
    bool allowed = true;
    bool complete = true;
    bool failIndex = false;
    bool failTokens = false;
    bool failRoots = false;
    String? selectedIos;
    bool allowOpen = true;
    final providerFiles = <String, File>{};
    bool rejectCopy = false;
    bool corruptCopy = false;
    bool rejectDelete = false;
    const movedUri = 'content://fixture/moved/policy';

    Map<String, Object?> pdf(String uri, String name, {String path = 'Internal/Download'}) =>
        {'uri': uri, 'name': name, 'folderPath': path, 'isDirectory': false,
          'sizeBytes': 100, 'lastModified': 1700000000000,
          'volumeName': 'external_primary'};

    Map<String, Object?> volumes(int generation) => {
      'external_primary': {'version': 'v1', 'generation': generation, 'label': 'Internal'},
    };
    int count(String method) => calls.where((c) => c.method == method).length;

    setUp(() {
      notices = StreamController<StorageChangeNotice>.broadcast();
      android = StorageLocationService.forTesting(TargetPlatform.android);
      rows = [pdf(one, 'Policy one.pdf')];
      // The native index is mocked, but direct discovery must exercise a
      // real, isolated filesystem. A nonexistent Android path on the host
      // correctly marks the discovery incomplete and cannot produce a cache.
      final shared = root.createTempSync('phone-volume-');
      primary = shared.uri.toString();
      addTearDown(() => shared.deleteSync(recursive: true));
      roots = [{'uri': primary, 'name': 'Internal'}];
      tokens = volumes(1);
      delta = {'complete': true, 'entries': <Object?>[], 'volumes': tokens,
        'touchedUris': <String>[], 'touchedPaths': <String>[],
        'mountedVolumes': ['external_primary']};
      calls = [];
      tree = {};
      allowed = true;
      complete = true;
      failIndex = false;
      failTokens = false;
      failRoots = false;
      selectedIos = null;
      allowOpen = true;
      rejectCopy = false;
      corruptCopy = false;
      rejectDelete = false;
      providerFiles.clear();
      SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
      addTearDown(notices.close);
      mockNative((call) async {
        calls.add(call);
        switch (call.method) {
          case 'hasAllFilesAccess':
            return allowed;
          case 'getPortableDataLocations':
            return {'rootUri': 'file:///storage/emulated/0/Android/media/com.docsgrid.mobile',
              'databaseUri': 'content://fixture/database', 'libraryUri': 'content://fixture/library',
              'recoveryUri': 'content://fixture/recovery', 'documentsUri': 'content://fixture/documents'};
          case 'getAccessibleScanRoots':
            if (failRoots) {
              throw PlatformException(code: 'DENIED');
            }
            return roots;
          case 'getSelectedFolder':
            return null;
          case 'choosePhoneFolder':
            final uri = selectedIos;
            if (uri == null) {
              return null;
            }
            roots = [{'uri': uri, 'name': 'Files'}];
            return {'uri': uri, 'name': 'Files'};
          case 'queryPhonePdfIndex':
            if (failIndex) {
              throw PlatformException(code: 'INDEX_FAILED');
            }
            return {'entries': rows, 'volumes': tokens, 'complete': complete};
          case 'queryPhonePdfChanges':
            return delta;
          case 'phonePdfVolumeSnapshot':
            if (failTokens) {
              throw PlatformException(code: 'TOKEN_FAILED');
            }
            return {'complete': true, 'volumes': tokens};
          case 'updateLocalPdfWatchDirectories':
            return ((call.arguments as Map)['paths'] as List).length;
          case 'phonePdfLastModifiedMillis':
            return 1700000000000;
          case 'openPdf':
            return allowOpen;
          case 'sha256Pdf':
            final file = providerFiles[(call.arguments as Map)['uri']];
            if (file == null) throw PlatformException(code: 'NOT_FOUND');
            return sha256.convert(file.readAsBytesSync()).toString();
          case 'copyPdfToPath':
            final args = call.arguments as Map;
            final source = providerFiles[args['sourceUri']];
            if (rejectCopy || source == null) return false;
            source.copySync(args['destinationPath'] as String);
            return true;
          case 'copyPdf':
            final args = call.arguments as Map;
            final source = providerFiles[args['sourceUri']];
            if (rejectCopy || source == null) throw PlatformException(code: 'COPY_DENIED');
            final target = File('${root.path}/phone-move-audit-target.pdf');
            if (corruptCopy) {
              target.writeAsStringSync('wrong content');
            } else {
              source.copySync(target.path);
            }
            providerFiles[movedUri] = target;
            rows.add(pdf(movedUri, args['name'] as String, path: 'Internal/Destination'));
            return movedUri;
          case 'samePhysicalPdf':
            return false;
          case 'deletePdf':
            final uri = (call.arguments as Map)['uri'];
            if (rejectDelete && uri == one) return false;
            final source = providerFiles.remove(uri);
            if (source == null) return false;
            source.deleteSync();
            rows.removeWhere((x) => x['uri'] == uri);
            return true;
          case 'listDirectory':
            final uri = (call.arguments as Map)['uri'];
            if (!tree.containsKey(uri)) {
              throw PlatformException(code: 'DENIED');
            }
            return tree[uri];
        }
        throw MissingPluginException(call.method);
      });
    });

    PhoneStorageBrowserScreen browser(WidgetTester tester) =>
        tester.widget<PhoneStorageBrowserScreen>(find.byType(PhoneStorageBrowserScreen));
    List<String> pdfUris(WidgetTester tester) => browser(tester).entries
        .where((x) => x['isDirectory'] != true)
        .map((x) => x['uri'] as String).toList();

    Future<void> tick(WidgetTester tester, {int cycles = 15}) async {
      for (var i = 0; i < cycles; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    Future<void> ready(WidgetTester tester, bool Function() predicate) async {
      for (var i = 0; i < 100; i++) {
        if (predicate()) {
          return;
        }
        await tick(tester, cycles: 1);
      }
      expect(predicate(), isTrue, reason: 'Phone index did not settle: ${calls.map((c) => c.method).toList()}');
    }

    Widget screen({bool active = true, bool phoneOnly = true, bool ios = false}) =>
        Scaffold(body: DocumentsScreen(
          key: const ValueKey('audit-phone-index'),
          phoneOnly: phoneOnly, active: active,
          phonePlatformForTesting: ios ? TargetPlatform.iOS : TargetPlatform.android,
          phoneStorageForTesting: ios ? StorageLocationService.forTesting(TargetPlatform.iOS) : android,
          phoneChangesForTesting: notices.stream,
        ));

    Future<void> mountPhone(WidgetTester tester, Widget child) async {
      tester.view.physicalSize = const Size(800, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // A provisional row hides the spinner before the native scan has fully
      // completed. Pump real I/O rather than advancing fake time indefinitely.
      await tester.pumpWidget(MaterialApp(home: child));
    }

    Future<void> start(WidgetTester tester, {bool active = true}) async {
      await mountPhone(tester, screen(active: active));
      final prefs = await SharedPreferences.getInstance();
      await ready(tester, () => count('queryPhonePdfIndex') > 0 &&
          prefs.getString(cacheKey) != null);
      await tick(tester);
      expect(browser(tester).isLoading, isFalse);
    }

    void notify({String uri = one}) => notices.add(StorageChangeNotice(
      mediaUris: [uri], requiresFullRefresh: false,
    ));

    testWidgets('Complete MediaStore index excludes managed Grid and system trash and persists only verified Phone rows', (tester) async {
      rows.add(pdf(two, 'Policy two.pdf'));
      rows.add(pdf('content://media/external_primary/file/9', 'Grid private.pdf',
          path: 'Internal/Android/media/com.docsgrid.mobile/Documents'));
      rows.add(pdf('content://media/external_primary/file/10', 'Trash.pdf',
          path: 'Internal/Download/.Trash'));
      await start(tester);
      expect(pdfUris(tester), unorderedEquals([one, two]));
      expect(count('listDirectory'), 0);
      final prefs = await SharedPreferences.getInstance();
      final cached = jsonDecode(prefs.getString(cacheKey)!) as Map;
      expect((cached['entries'] as List).map((x) => (x as Map)['uri']), unorderedEquals([one, two]));
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Precise MediaStore event renames one row without full scan or changing unrelated file', (tester) async {
      rows.add(pdf(two, 'Unchanged.pdf'));
      await start(tester);
      final initial = count('queryPhonePdfIndex');
      delta = {'complete': true, 'entries': [pdf(one, 'Renewed.pdf')],
        'volumes': volumes(2), 'touchedUris': [one], 'touchedPaths': <String>[],
        'mountedVolumes': ['external_primary']};
      notify();
      await ready(tester, () => browser(tester).entries.any((x) => x['name'] == 'Renewed.pdf'));
      expect(count('queryPhonePdfIndex'), initial);
      expect(count('queryPhonePdfChanges'), 1);
      expect(pdfUris(tester), unorderedEquals([one, two]));
      expect(browser(tester).entries.singleWhere((x) => x['uri'] == two)['name'], 'Unchanged.pdf');
      expect(calls.lastWhere((c) => c.method == 'queryPhonePdfChanges').arguments,
          {
            'mediaUris': [one],
            'paths': [
              '${Uri.parse(primary).toFilePath().replaceFirst(RegExp(r'/+
      await tick(tester);
      await disposeScreen(tester);
    });

    testWidgets('Precise deletion event removes only touched MediaStore row', (tester) async {
      rows.add(pdf(two, 'Keep.pdf'));
      await start(tester);
      delta = {'complete': true, 'entries': <Object?>[], 'volumes': volumes(2),
        'touchedUris': [one], 'touchedPaths': <String>[],
        'mountedVolumes': ['external_primary']};
      final initial = count('queryPhonePdfIndex');
      notify();
      await ready(tester, () => pdfUris(tester).length == 1 && pdfUris(tester).single == two);
      expect(count('queryPhonePdfIndex'), initial);
      expect(count('queryPhonePdfChanges'), 1);
      expect(await db.query('documents'), isEmpty);
      await tick(tester);
      await disposeScreen(tester);
    });

    testWidgets('Unchanged precise event preserves row and avoids full scan', (tester) async {
      await start(tester);
      delta = {'complete': true, 'entries': [pdf(one, 'Policy one.pdf')],
        'volumes': volumes(2), 'touchedUris': [one], 'touchedPaths': <String>[],
        'mountedVolumes': ['external_primary']};
      final before = count('queryPhonePdfIndex');
      notify();
      await ready(tester, () => count('queryPhonePdfChanges') == 1);
      await tick(tester);
      expect(count('queryPhonePdfIndex'), before);
      expect(pdfUris(tester), [one]);
      await disposeScreen(tester);
    });

    for (final incompatible in [false, true]) {
      testWidgets('Incomplete or incompatible delta falls back to authoritative full scan: $incompatible', (tester) async {
        await start(tester);
        rows = [pdf(two, 'Replacement.pdf')];
        delta = {'complete': incompatible, 'entries': <Object?>[],
          'volumes': {'external_primary': {'version': 'reset', 'generation': 0, 'label': 'Internal'}},
          'touchedUris': [one], 'touchedPaths': <String>[], 'mountedVolumes': ['external_primary']};
        final initial = count('queryPhonePdfIndex');
        notify();
        await ready(tester, () => pdfUris(tester).contains(two));
        expect(count('queryPhonePdfIndex'), initial + 1);
        expect(pdfUris(tester), [two]);
        expect(count('queryPhonePdfChanges'), 1);
        await tick(tester);
        await disposeScreen(tester);
      });
    }

    testWidgets('Hidden tab queues changes until it becomes active', (tester) async {
      await start(tester);
      await tester.pumpWidget(MaterialApp(home: screen(active: false)));
      await tick(tester);
      delta = {'complete': true, 'entries': [pdf(two, 'Added.pdf')],
        'volumes': volumes(2), 'touchedUris': [two], 'touchedPaths': <String>[],
        'mountedVolumes': ['external_primary']};
      notify(uri: two);
      await tick(tester);
      expect(count('queryPhonePdfChanges'), 0);
      await tester.pumpWidget(MaterialApp(home: screen()));
      await ready(tester, () => pdfUris(tester).contains(two));
      expect(count('queryPhonePdfChanges'), 1);
      expect(pdfUris(tester), unorderedEquals([one, two]));
      await tick(tester);
      await disposeScreen(tester);
    });

    for (final changed in [false, true]) {
      testWidgets('Resume reuses verified volume baseline only when generation is unchanged: $changed', (tester) async {
        await start(tester);
        final initial = count('queryPhonePdfIndex');
        if (changed) {
          tokens = volumes(2);
          rows = [pdf(two, 'Changed while away.pdf')];
        }
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await ready(tester, () => count('phonePdfVolumeSnapshot') > 0);
        await tick(tester);
        if (changed) {
          await ready(tester, () => pdfUris(tester).contains(two));
          expect(count('queryPhonePdfIndex'), initial + 1);
          expect(pdfUris(tester), [two]);
        } else {
          expect(count('queryPhonePdfIndex'), initial);
          expect(pdfUris(tester), [one]);
        }
        await disposeScreen(tester);
      });
    }

    testWidgets('Resume token provider failure refreshes safely rather than deleting cached rows', (tester) async {
      await start(tester);
      failTokens = true;
      final initial = count('queryPhonePdfIndex');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await ready(tester, () => count('queryPhonePdfIndex') > initial);
      await tick(tester);
      expect(pdfUris(tester), [one]);
      await disposeScreen(tester);
    });

    testWidgets('Permission revoked with no persisted grants suppresses stale Phone entries', (tester) async {
      await start(tester);
      allowed = false;
      roots = [];
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await ready(tester, () => pdfUris(tester).isEmpty && !browser(tester).isLoading);
      expect(count('requestAllFilesAccess'), 0);
      await disposeScreen(tester);
    });

    testWidgets('Failed full refresh retains last available verified index', (tester) async {
      await start(tester);
      failRoots = true;
      notices.add(const StorageChangeNotice());
      await ready(tester, () => find.textContaining('Could not refresh Phone Storage.').evaluate().isNotEmpty);
      expect(pdfUris(tester), [one]);
      await disposeScreen(tester);
    });

    for (final failed in [false, true]) {
      testWidgets('Incomplete or failed MediaStore uses granted SAF tree without broad scanning: $failed', (tester) async {
        roots = [{'uri': cloud, 'name': 'Cloud'}];
        complete = false;
        failIndex = failed;
        tree[cloud] = [
          {'uri': 'content://fixture/cloud/policy', 'name': 'Cloud policy.pdf', 'isDirectory': false, 'size': 512},
          {'uri': 'content://fixture/cloud/folder', 'name': 'Nested', 'isDirectory': true},
        ];
        tree['content://fixture/cloud/folder'] = [
          {'uri': 'content://fixture/cloud/folder/invoice', 'name': 'Invoice.pdf', 'isDirectory': false, 'size': 256},
        ];
        await start(tester);
        expect(pdfUris(tester), unorderedEquals(['content://fixture/cloud/policy',
          'content://fixture/cloud/folder/invoice']));
        expect(count('listDirectory'), greaterThanOrEqualTo(3));
        expect(await db.query('documents'), isEmpty);
        await disposeScreen(tester);
      });
    }

    testWidgets('Denied Android all-files permission retains explicitly granted SAF location', (tester) async {
      allowed = false;
      roots = [{'uri': cloud, 'name': 'Cloud'}];
      tree[cloud] = [{'uri': 'content://fixture/cloud/policy', 'name': 'Granted.pdf',
        'isDirectory': false, 'size': 200}];
      await mountPhone(tester, screen());
      await ready(tester, () => pdfUris(tester).contains('content://fixture/cloud/policy'));
      await tick(tester);
      expect(count('queryPhonePdfIndex'), 0);
      expect(count('requestAllFilesAccess'), 0);
      expect(pdfUris(tester), ['content://fixture/cloud/policy']);
      await disposeScreen(tester);
    });

    for (final selected in [false, true]) {
      testWidgets('iOS Phone requests only explicit Files folder and respects cancellation: $selected', (tester) async {
        roots = [];
        selectedIos = selected ? cloud : null;
        tree[cloud] = [{'uri': 'content://fixture/cloud/policy', 'name': 'Files policy.pdf',
          'isDirectory': false, 'size': 200}];
        await mountPhone(tester, screen(ios: true));
        await ready(tester, () => count('choosePhoneFolder') == 1 && !browser(tester).isLoading);
        await tick(tester);
        expect(browser(tester).rootName, 'Files');
        expect(count('hasAllFilesAccess'), 0);
        expect(count('queryPhonePdfIndex'), 0);
        expect(pdfUris(tester), selected ? ['content://fixture/cloud/policy'] : <String>[]);
        expect(await db.query('documents'), isEmpty);
        await disposeScreen(tester);
      });
    }

    Future<void> startSearch(WidgetTester tester, {String term = 'Policy'}) async {
      final prefs = await SharedPreferences.getInstance();
      for (final key in HomeSections.keys) {
        await prefs.setBool(HomeSections.prefix + key, false);
      }
      await mountPhone(tester, screen(phoneOnly: false));
      final search = find.byKey(const ValueKey('tour-home-search'));
      await ready(tester, () => search.evaluate().length == 1);
      await tester.enterText(search, term);
      await ready(tester, () => count('queryPhonePdfIndex') > 0 &&
          prefs.getString(cacheKey) != null);
      await tick(tester);
      final phoneTab = find.byKey(const ValueKey('home-search-phone-tab'));
      await ready(tester, () => phoneTab.evaluate().length == 1);
      await tester.tap(phoneTab);
      await tick(tester);
    }

    Finder phoneRow(String uri) => find.byKey(ValueKey('home-phone-pdf-$uri'));

    Future<void> hold(WidgetTester tester, String uri) async {
      await ready(tester, () => phoneRow(uri).evaluate().length == 1);
      await tester.ensureVisible(phoneRow(uri));
      await tester.longPress(phoneRow(uri));
      await tick(tester);
    }

    void prepareOriginal() {
      final source = File('${root.path}/phone-move-audit-source.pdf')
        ..writeAsStringSync('%PDF-1.4 source remains unchanged unless verified move');
      providerFiles[one] = source;
      final target = File('${root.path}/phone-move-audit-target.pdf');
      if (target.existsSync()) target.deleteSync();
      tree[primary] = [
        {'name': 'Destination', 'uri': cloud, 'isDirectory': true},
      ];
      tree[cloud] = [];
    }

    testWidgets('Home Phone search uses all name terms and clears selection on source switch', (tester) async {
      rows.add(pdf(two, 'Policy two.pdf', path: 'Internal/Other'));
      rows.add(pdf('content://fixture/invoice', 'Invoice.pdf'));
      await startSearch(tester, term: 'policy one');
      expect(phoneRow(one), findsOneWidget);
      expect(phoneRow(two), findsNothing);
      expect(phoneRow('content://fixture/invoice'), findsNothing);
      await hold(tester, one);
      expect(find.text('1 selected'), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('home-search-grid-tab')));
      expect(find.byKey(const ValueKey('home-phone-search-selection-toolbar')), findsNothing);
      await tap(tester, find.byKey(const ValueKey('home-search-phone-tab')));
      expect(phoneRow(one), findsOneWidget);
      expect(find.text('1 selected'), findsNothing);
      await tap(tester, find.byTooltip('Clear search'));
      await tick(tester);
      expect(find.byKey(const ValueKey('home-search-phone-tab')), findsNothing);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone selection selects all matches and toggles individual row without touching files', (tester) async {
      rows.add(pdf(two, 'Policy two.pdf'));
      await startSearch(tester);
      await hold(tester, one);
      await tap(tester, find.byTooltip('Select all'));
      expect(find.text('2 selected'), findsOneWidget);
      await tap(tester, phoneRow(two));
      expect(find.text('1 selected'), findsOneWidget);
      await tap(tester, find.byTooltip('Select all'));
      expect(find.text('2 selected'), findsOneWidget);
      await tap(tester, find.byTooltip('Clear all selection'));
      expect(find.byKey(const ValueKey('home-phone-search-selection-toolbar')), findsNothing);
      expect(count('deletePdf'), 0);
      expect(count('copyPdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone details and location display exact source and do not change metadata', (tester) async {
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'File Location');
      expect(find.text('Internal/Download'), findsOneWidget);
      await tap(tester, find.text('Close'));
      await action(tester, 'Policy one.pdf', 'Details');
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('Policy one.pdf'), findsWidgets);
      await tap(tester, find.text('Close'));
      expect(count('copyPdf'), 0);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone open dispatch records recent identity without creating a Grid PDF', (tester) async {
      await startSearch(tester);
      await tap(tester, phoneRow(one));
      final prefs = await SharedPreferences.getInstance();
      await ready(tester, () => (prefs.getStringList(PhoneRecentHistory.storageKey) ?? []).any((x) => x.contains(one)));
      expect(count('openPdf'), 1);
      expect(calls.singleWhere((c) => c.method == 'openPdf').arguments, {'uri': one});
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone failed chooser never adds a recent or Grid record', (tester) async {
      allowOpen = false;
      await startSearch(tester);
      await tap(tester, phoneRow(one));
      await ready(tester, () => find.textContaining('Could not open Policy one.pdf:').evaluate().isNotEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(PhoneRecentHistory.storageKey) ?? [], isEmpty);
      expect(count('openPdf'), 1);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone star toggles the same native URI without importing it', (tester) async {
      await startSearch(tester);
      final prefs = await SharedPreferences.getInstance();
      await action(tester, 'Policy one.pdf', 'Add to Star');
      await ready(tester, () => (prefs.getStringList(PhoneStarRepository.storageKey) ?? []).any((x) => x.contains(one)));
      await action(tester, 'Policy one.pdf', 'Remove from Star');
      await ready(tester, () => (prefs.getStringList(PhoneStarRepository.storageKey) ?? []).isEmpty);
      expect(count('copyPdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    // These actions deliberately show a busy indicator until a dialog choice
    // or filesystem operation finishes. Pump real I/O and wait for the
    // expected result, not for all animations to become idle.
    Future<void> bulkTap(WidgetTester tester, Finder finder) async {
      await ready(tester, () => finder.evaluate().length == 1);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tick(tester, cycles: 10);
    }

    testWidgets('Home Phone bulk share denies missing provider file without deleting originals or clearing selection', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      rejectCopy = true;
      await startSearch(tester);
      final bytes = providerFiles[one]!.readAsBytesSync();
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Share selected'));
      await ready(tester, () => find.textContaining('Could not complete selected Phone PDF action:').evaluate().isNotEmpty);
      expect(find.text('2 selected'), findsOneWidget);
      expect(providerFiles[one]!.readAsBytesSync(), bytes);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone bulk trash cancellation retains both selected sources', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      await startSearch(tester);
      final bytes = providerFiles[one]!.readAsBytesSync();
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Move selected to Recycle Bin'));
      await waitFor(tester, find.byType(AlertDialog));
      await bulkTap(tester, find.text('Cancel'));
      expect(find.text('2 selected'), findsOneWidget);
      expect(providerFiles[one]!.readAsBytesSync(), bytes);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone bulk move opens one destination chooser and cancel keeps selection', (tester) async {
      rows.add(pdf(two, 'Policy two.pdf'));
      await startSearch(tester);
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Move selected'));
      await waitFor(tester, find.text('Choose Phone or Grid Storage'));
      await bulkTap(tester, find.byTooltip('Cancel'));
      expect(find.text('2 selected'), findsOneWidget);
      expect(count('copyPdf'), 0);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    for (final outcome in ['verified', 'checksum mismatch', 'delete denied']) {
      testWidgets('Phone physical move uses verified destination and preserves original on failure: $outcome', (tester) async {
        prepareOriginal();
        corruptCopy = outcome == 'checksum mismatch';
        rejectDelete = outcome == 'delete denied';
        final source = providerFiles[one]!;
        final bytes = source.readAsBytesSync();
        await startSearch(tester);
        await action(tester, 'Policy one.pdf', 'Move');
        await tap(tester, find.text('Internal'));
        await tap(tester, find.text('Destination'));
        await bulkTap(tester, find.text('Move here'));
        if (outcome == 'verified') {
          await ready(tester, () => !source.existsSync() && phoneRow(one).evaluate().isEmpty);
          expect(providerFiles[movedUri]!.readAsBytesSync(), bytes);
          expect(count('deletePdf'), 1);
        } else {
          await ready(tester, () => find.textContaining('Phone PDF was not moved:').evaluate().isNotEmpty);
          expect(source.readAsBytesSync(), bytes);
          expect(phoneRow(one), findsOneWidget);
          if (outcome == 'checksum mismatch') {
            expect(providerFiles.containsKey(movedUri), isFalse);
            expect(calls.lastWhere((c) => c.method == 'deletePdf').arguments, {'uri': movedUri});
          } else {
            expect(providerFiles[movedUri]!.readAsBytesSync(), bytes);
            expect(calls.lastWhere((c) => c.method == 'deletePdf').arguments, {'uri': one});
          }
        }
        expect(await db.query('documents'), isEmpty);
        await tick(tester);
        await disposeScreen(tester);
      });
    }

    testWidgets('Home Phone bulk move verifies source removal and reports failed second PDF independently', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await startSearch(tester);
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Move selected'));
      await bulkTap(tester, find.text('Internal'));
      await bulkTap(tester, find.text('Destination'));
      await bulkTap(tester, find.text('Move here'));
      await ready(tester, () => !source.existsSync() &&
          find.textContaining('1 Phone PDFs were kept in their original folders.').evaluate().isNotEmpty);
      expect(providerFiles[movedUri]!.readAsBytesSync(), bytes);
      expect(phoneRow(two), findsOneWidget);
      expect(phoneRow(one), findsNothing);
      expect(count('deletePdf'), 1);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Confirmed Phone recycle archives verified bytes with original folder provenance before removing source', (tester) async {
      prepareOriginal();
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'Delete');
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => !source.existsSync());
      await tick(tester);
      final record = (await db.query('documents')).single;
      expect(record['deleted_at'], isNotNull);
      expect(record['source'], 'phone_storage_recycle_bin');
      expect(File(record['storage_uri'] as String).readAsBytesSync(), bytes);
      final origin = (jsonDecode(record['metadata_json'] as String) as Map)['phoneTrashOrigin'] as Map;
      expect(origin['sourceUri'], one);
      expect(origin['folderPath'], 'Internal/Download');
      expect(origin['rootUri'], primary);
      expect(count('deletePdf'), 1);
      await disposeScreen(tester);
    });

    testWidgets('Phone recycle provider deletion denial keeps source and independent archive', (tester) async {
      prepareOriginal();
      rejectDelete = true;
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'Delete');
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => find.textContaining('Could not safely move PDF to Recycle Bin').evaluate().isNotEmpty);
      expect(source.readAsBytesSync(), bytes);
      final record = (await db.query('documents')).single;
      expect(record['deleted_at'], isNotNull);
      expect(File(record['storage_uri'] as String).readAsBytesSync(), bytes);
      expect(count('deletePdf'), 1);
      await disposeScreen(tester);
    });

    testWidgets('Phone recycle fails closed on inaccessible original folder', (tester) async {
      prepareOriginal();
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await startSearch(tester);
      roots = [];
      await action(tester, 'Policy one.pdf', 'Delete');
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => find.textContaining('Original Phone storage is not accessible').evaluate().isNotEmpty);
      expect(source.readAsBytesSync(), bytes);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Phone bulk recycle archives accessible original and keeps failed second PDF', (tester) async {
      prepareOriginal();
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      rows.add(pdf(two, 'Policy two.pdf'));
      await startSearch(tester);
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Move selected to Recycle Bin'));
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => !source.existsSync() && find.textContaining('1 Phone PDF originals were kept safely.').evaluate().isNotEmpty);
      final record = (await db.query('documents')).single;
      expect(record['deleted_at'], isNotNull);
      expect(File(record['storage_uri'] as String).readAsBytesSync(), bytes);
      expect(phoneRow(two), findsOneWidget);
      expect(phoneRow(one), findsNothing);
      expect(count('deletePdf'), 1);
      await disposeScreen(tester);
    });

    for (final denied in [false, true]) {
      testWidgets('Phone to Grid import verifies archive and handles source deletion result: $denied', (tester) async {
        prepareOriginal();
        rejectDelete = denied;
        final source = providerFiles[one]!;
        final bytes = source.readAsBytesSync();
        await startSearch(tester);
        await action(tester, 'Policy one.pdf', 'Move to Grid');
        await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(FilledButton, 'Move')));
        await ready(tester, () => count('deletePdf') > 0);
        await tick(tester, cycles: 30);
        final record = (await db.query('documents')).single;
        expect(record['deleted_at'], isNull);
        expect(File(record['storage_uri'] as String).readAsBytesSync(), bytes);
        expect(source.existsSync(), denied);
        if (denied) {
          expect(source.readAsBytesSync(), bytes);
          expect(find.textContaining('moves not confirmed'), findsWidgets);
        }
        await disposeScreen(tester);
      });
    }

    testWidgets('Existing Grid duplicate prevents removal of Phone original', (tester) async {
      prepareOriginal();
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await tester.runAsync(() => DocumentRepository().importScannedPdf(source, displayName: 'Existing Grid policy'));
      final before = await db.query('documents');
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'Move to Grid');
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(FilledButton, 'Move')));
      await ready(tester, () => find.textContaining('This PDF already exists in Grid.').evaluate().isNotEmpty);
      expect(await db.query('documents'), before);
      expect(source.readAsBytesSync(), bytes);
      expect(count('deletePdf'), 0);
      await disposeScreen(tester);
    });

    testWidgets('Star follows verified physical move without retaining stale locator', (tester) async {
      prepareOriginal();
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'Add to Star');
      final prefs = await SharedPreferences.getInstance();
      await ready(tester, () => (prefs.getStringList(PhoneStarRepository.storageKey) ?? []).any((x) => x.contains(one)));
      await action(tester, 'Policy one.pdf', 'Move');
      await bulkTap(tester, find.text('Internal'));
      await bulkTap(tester, find.text('Destination'));
      await bulkTap(tester, find.text('Move here'));
      await ready(tester, () => (prefs.getStringList(PhoneStarRepository.storageKey) ?? []).any((x) => x.contains(movedUri)));
      final record = jsonDecode(prefs.getStringList(PhoneStarRepository.storageKey)!.single) as Map;
      expect(record['uri'], movedUri);
      expect(record['folderPath'], 'Internal/Destination');
      expect(providerFiles[movedUri]!.existsSync(), isTrue);
      expect(await db.query('documents'), isEmpty);
      await tick(tester);
      await disposeScreen(tester);
    });

    Future<void> startHomePhone(WidgetTester tester, {bool duplicates = false}) async {
      final prefs = await SharedPreferences.getInstance();
      for (final key in HomeSections.keys) {
        await prefs.setBool(HomeSections.prefix + key, duplicates && key == 'duplicates');
      }
      await HomeSections.load();
      await mountPhone(tester, screen(phoneOnly: false));
      await ready(tester, () => count('queryPhonePdfIndex') > 0 && prefs.getString(cacheKey) != null);
      await tick(tester);
    }

    Future<void> phoneRecent(WidgetTester tester) async {
      final card = find.byKey(const ValueKey('tour-recent'));
      await ready(tester, () => card.evaluate().length == 1);
      await bulkTap(tester, find.descendant(of: card, matching: find.text('Phone')));
      await tick(tester);
    }


    testWidgets('Fresh Android install displays unindexed WhatsApp PDF in Phone without importing it', (tester) async {
      final shared=Directory('${root.path}/whatsapp-phone-volume')..createSync();
      final file=File('${shared.path}/Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Documents/Received policy.pdf');
      file.parent.createSync(recursive:true);
      File('${file.parent.path}/.nomedia').writeAsStringSync('');
      file.writeAsStringSync('%PDF-1.4 received policy');
      roots=[{'uri':shared.uri.toString(),'name':'Internal'}];
      rows=[];
      await start(tester);
      expect(pdfUris(tester),[file.uri.toString()]);
      expect(browser(tester).entries.single['name'],'Received policy.pdf');
      expect(browser(tester).entries.single['sizeBytes'],file.lengthSync());
      expect(count('listDirectory'),0);
      expect(file.readAsStringSync(),'%PDF-1.4 received policy');
      expect(await db.query('documents'),isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home discovers WhatsApp Business download on resume even with unchanged MediaStore generation', (tester) async {
      final shared=Directory('${root.path}/whatsapp-home-volume')..createSync();
      roots=[{'uri':shared.uri.toString(),'name':'Internal'}];
      final file=File('${shared.path}/Android/media/com.whatsapp.w4b/WhatsApp Business/Media/WhatsApp Business Documents/Business policy.pdf');
      file.parent.createSync(recursive:true);
      File('${file.parent.path}/.nomedia').writeAsStringSync('');
      await startHomePhone(tester);
      final initial=count('queryPhonePdfIndex');
      // The marker already exists; the PDF arrives during the inactive interval.
      file.writeAsStringSync('%PDF-1.4 business');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await ready(tester,()=>count('queryPhonePdfIndex')>initial);
      await tick(tester,cycles:35);
      await bulkTap(tester,find.text('Phone PDFs'));
      await ready(tester,()=>find.byType(PhoneStorageBrowserScreen).evaluate().length==1);
      expect(pdfUris(tester),unorderedEquals([one,file.uri.toString()]));
      expect(file.readAsStringSync(),'%PDF-1.4 business');
      expect(await db.query('documents'),isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone metric opens real indexed browser without starting another full scan', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      await startHomePhone(tester);
      final scans = count('queryPhonePdfIndex');
      await bulkTap(tester, find.text('Phone PDFs'));
      await ready(tester, () => find.byType(PhoneStorageBrowserScreen).evaluate().length == 1);
      expect(pdfUris(tester), unorderedEquals([one, two]));
      expect(count('queryPhonePdfIndex'), scans);
      expect(await db.query('documents'), isEmpty);
      await tester.pageBack();
      await tick(tester);
      expect(find.byType(PhoneStorageBrowserScreen), findsNothing);
      expect(providerFiles[one]!.existsSync(), isTrue);
      await disposeScreen(tester);
    });

    for (final result in ['cancel', 'unreadable', 'verified']) {
      testWidgets('Restored Phone reference requires explicit verified relink: $result', (tester) async {
        prepareOriginal();
        final original = providerFiles[one]!;
        final bytes = original.readAsBytesSync();
        final record = {'uri': 'content://old-device/policy', 'name': 'Old policy.pdf',
          'referenceId': 'portable-policy', 'openedAt': stamp};
        await PhonePortableState.restoreAsPending({
          'format': PhonePortableState.format, 'version': PhonePortableState.version,
          'stars': [record], 'recent': [record],
        });
        await startHomePhone(tester);
        await phoneRecent(tester);
        final pending = find.byKey(const ValueKey('phone-recent-missing://phone-reference/portable-policy'));
        await ready(tester, () => pending.evaluate().length == 1);
        await bulkTap(tester, pending);
        await ready(tester, () => find.text('Re-link Phone PDF').evaluate().length == 1);
        final dialog = find.byType(AlertDialog);
        final field = find.descendant(of: dialog, matching: find.byType(TextField));
        await tester.enterText(field, 'no match');
        await tick(tester);
        expect(find.descendant(of: dialog, matching: find.text('Policy one.pdf')), findsNothing);
        await tester.enterText(field, 'policy one');
        await tick(tester);
        if (result == 'cancel') {
          await bulkTap(tester, find.descendant(of: dialog, matching: find.text('Cancel')));
        } else {
          if (result == 'unreadable') providerFiles.remove(one);
          await bulkTap(tester, find.descendant(of: dialog, matching: find.text('Policy one.pdf')));
        }
        await tick(tester, cycles: 30);
        if (result == 'verified') {
          expect(await PhonePortableState.pending(), isEmpty);
          expect((await PhoneStarRepository.list()).single['uri'], one);
          final prefs = await SharedPreferences.getInstance();
          final recent = prefs.getStringList(PhoneRecentHistory.storageKey)!;
          expect(recent.any((r) => (jsonDecode(r) as Map)['uri'] == one), isTrue);
          expect(pending, findsNothing);
          expect(count('sha256Pdf'), greaterThan(0));
        } else {
          expect((await PhonePortableState.pending()).single['referenceId'], 'portable-policy');
          expect((await PhoneStarRepository.list()).single['needsRelinking'], isTrue);
          if (result == 'unreadable') {
            expect(find.textContaining('Could not reconnect the PDF'), findsOneWidget);
          }
        }
        expect(original.readAsBytesSync(), bytes);
        expect(count('deletePdf'), 0);
        expect(await db.query('documents'), isEmpty);
        await disposeScreen(tester);
      });
    }

    testWidgets('Home Phone Recent bulk archive removes only verified source and keeps inaccessible one', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      final original = providerFiles[one]!;
      final bytes = original.readAsBytesSync();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(PhoneRecentHistory.storageKey, [
        jsonEncode({'uri': one, 'name': 'Policy one.pdf', 'openedAt': stamp, 'folderPath': 'Internal/Download'}),
        jsonEncode({'uri': two, 'name': 'Policy two.pdf', 'openedAt': stamp, 'folderPath': 'Internal/Download'}),
      ]);
      await startHomePhone(tester);
      await phoneRecent(tester);
      final tile = find.byKey(const ValueKey('phone-recent-content://media/external_primary/file/1'));
      await ready(tester, () => tile.evaluate().length == 1);
      await tester.longPress(tile);
      await tick(tester);
      await bulkTap(tester, find.text('Select all'));
      await bulkTap(tester, find.text('Delete'));
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => !original.existsSync());
      await tick(tester, cycles: 35);
      final archive = (await db.query('documents')).single;
      expect(archive['deleted_at'], isNotNull);
      expect(File(archive['storage_uri'] as String).readAsBytesSync(), bytes);
      expect(count('deletePdf'), 1);
      expect((prefs.getStringList(PhoneRecentHistory.storageKey) ?? []).any((r) => (jsonDecode(r) as Map)['uri'] == one), isFalse);
      expect((prefs.getStringList(PhoneRecentHistory.storageKey) ?? []).any((r) => (jsonDecode(r) as Map)['uri'] == two), isTrue);
      await disposeScreen(tester);
    });

    testWidgets('Actual Home duplicate callback re-verifies Grid and Phone copies before recycling Grid', (tester) async {
      prepareOriginal();
      final external = providerFiles[one]!;
      final bytes = external.readAsBytesSync();
      await insertPdf('duplicate-grid', 'Grid duplicate');
      final grid = File('${root.path}/duplicate-grid.pdf')..writeAsBytesSync(bytes);
      await db.update('documents', {'size_bytes': bytes.length}, where: 'id = ?', whereArgs: ['duplicate-grid']);
      rows = [pdf(one, 'Policy one.pdf')..['sizeBytes'] = bytes.length];
      const duplicateChannel = MethodChannel('docsgrid/duplicates');
      var verified = 0;
      messenger.setMockMethodCallHandler(duplicateChannel, (call) async {
        final args = call.arguments as Map;
        final uri = args['uri'] as String;
        final file = uri == one ? external : uri == grid.path ? grid : null;
        if (file == null || !file.existsSync()) throw PlatformException(code: 'NOT_FOUND');
        if (args['hash'] == true) verified++;
        return {'identity': file.path, 'revision': file.lastModifiedSync().millisecondsSinceEpoch.toString(),
          'size': file.lengthSync(), if (args['hash'] == true) 'digest': sha256.convert(file.readAsBytesSync()).toString()};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(duplicateChannel, null));
      await db.execute('DROP TABLE IF EXISTS duplicate_hash_cache_v1');
      await db.execute('DROP TABLE IF EXISTS duplicate_saved_groups_v1');
      await db.execute('DROP TABLE IF EXISTS duplicate_scan_state_v1');
      await startHomePhone(tester, duplicates: true);
      final card = find.byKey(const ValueKey('home-duplicate-files-card'));
      await bulkTap(tester, card);
      final gridTile = find.byKey(ValueKey('duplicate-copy-${grid.path}'));
      await ready(tester, () => gridTile.evaluate().length == 1);
      Future<void> menu(Finder row, String label) async {
        await bulkTap(tester, find.descendant(of: row, matching: find.byType(PopupMenuButton<String>)));
        await bulkTap(tester, find.text(label));
      }
      await menu(gridTile, 'File location');
      await ready(tester, () => find.text('File Location').evaluate().length == 1);
      await bulkTap(tester, find.text('Close'));
      await menu(gridTile, 'Details');
      await ready(tester, () => find.text('Full PDF name').evaluate().length == 1);
      await bulkTap(tester, find.text('Close'));
      await menu(gridTile, 'Move to Recycle Bin');
      await bulkTap(tester, find.text('Verify and move'));
      await ready(tester, () => find.text('No verified duplicate groups in this view.').evaluate().isNotEmpty);
      final saved = (await db.query('documents')).single;
      expect(saved['id'], 'duplicate-grid');
      expect(saved['deleted_at'], isNotNull);
      expect(grid.readAsBytesSync(), bytes);
      expect(external.readAsBytesSync(), bytes);
      expect(verified, greaterThanOrEqualTo(6));
      expect(count('deletePdf'), 0);
      await tick(tester);
      await disposeScreen(tester);
    });

  });

}
), '')}/Download/Policy one.pdf',
            ],
          });
      await tick(tester);
      await disposeScreen(tester);
    });

    testWidgets('Precise deletion event removes only touched MediaStore row', (tester) async {
      rows.add(pdf(two, 'Keep.pdf'));
      await start(tester);
      delta = {'complete': true, 'entries': <Object?>[], 'volumes': volumes(2),
        'touchedUris': [one], 'touchedPaths': <String>[],
        'mountedVolumes': ['external_primary']};
      final initial = count('queryPhonePdfIndex');
      notify();
      await ready(tester, () => pdfUris(tester).length == 1 && pdfUris(tester).single == two);
      expect(count('queryPhonePdfIndex'), initial);
      expect(count('queryPhonePdfChanges'), 1);
      expect(await db.query('documents'), isEmpty);
      await tick(tester);
      await disposeScreen(tester);
    });

    testWidgets('Unchanged precise event preserves row and avoids full scan', (tester) async {
      await start(tester);
      delta = {'complete': true, 'entries': [pdf(one, 'Policy one.pdf')],
        'volumes': volumes(2), 'touchedUris': [one], 'touchedPaths': <String>[],
        'mountedVolumes': ['external_primary']};
      final before = count('queryPhonePdfIndex');
      notify();
      await ready(tester, () => count('queryPhonePdfChanges') == 1);
      await tick(tester);
      expect(count('queryPhonePdfIndex'), before);
      expect(pdfUris(tester), [one]);
      await disposeScreen(tester);
    });

    for (final incompatible in [false, true]) {
      testWidgets('Incomplete or incompatible delta falls back to authoritative full scan: $incompatible', (tester) async {
        await start(tester);
        rows = [pdf(two, 'Replacement.pdf')];
        delta = {'complete': incompatible, 'entries': <Object?>[],
          'volumes': {'external_primary': {'version': 'reset', 'generation': 0, 'label': 'Internal'}},
          'touchedUris': [one], 'touchedPaths': <String>[], 'mountedVolumes': ['external_primary']};
        final initial = count('queryPhonePdfIndex');
        notify();
        await ready(tester, () => pdfUris(tester).contains(two));
        expect(count('queryPhonePdfIndex'), initial + 1);
        expect(pdfUris(tester), [two]);
        expect(count('queryPhonePdfChanges'), 1);
        await tick(tester);
        await disposeScreen(tester);
      });
    }

    testWidgets('Hidden tab queues changes until it becomes active', (tester) async {
      await start(tester);
      await tester.pumpWidget(MaterialApp(home: screen(active: false)));
      await tick(tester);
      delta = {'complete': true, 'entries': [pdf(two, 'Added.pdf')],
        'volumes': volumes(2), 'touchedUris': [two], 'touchedPaths': <String>[],
        'mountedVolumes': ['external_primary']};
      notify(uri: two);
      await tick(tester);
      expect(count('queryPhonePdfChanges'), 0);
      await tester.pumpWidget(MaterialApp(home: screen()));
      await ready(tester, () => pdfUris(tester).contains(two));
      expect(count('queryPhonePdfChanges'), 1);
      expect(pdfUris(tester), unorderedEquals([one, two]));
      await tick(tester);
      await disposeScreen(tester);
    });

    for (final changed in [false, true]) {
      testWidgets('Resume reuses verified volume baseline only when generation is unchanged: $changed', (tester) async {
        await start(tester);
        final initial = count('queryPhonePdfIndex');
        if (changed) {
          tokens = volumes(2);
          rows = [pdf(two, 'Changed while away.pdf')];
        }
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await ready(tester, () => count('phonePdfVolumeSnapshot') > 0);
        await tick(tester);
        if (changed) {
          await ready(tester, () => pdfUris(tester).contains(two));
          expect(count('queryPhonePdfIndex'), initial + 1);
          expect(pdfUris(tester), [two]);
        } else {
          expect(count('queryPhonePdfIndex'), initial);
          expect(pdfUris(tester), [one]);
        }
        await disposeScreen(tester);
      });
    }

    testWidgets('Resume token provider failure refreshes safely rather than deleting cached rows', (tester) async {
      await start(tester);
      failTokens = true;
      final initial = count('queryPhonePdfIndex');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await ready(tester, () => count('queryPhonePdfIndex') > initial);
      await tick(tester);
      expect(pdfUris(tester), [one]);
      await disposeScreen(tester);
    });

    testWidgets('Permission revoked with no persisted grants suppresses stale Phone entries', (tester) async {
      await start(tester);
      allowed = false;
      roots = [];
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await ready(tester, () => pdfUris(tester).isEmpty && !browser(tester).isLoading);
      expect(count('requestAllFilesAccess'), 0);
      await disposeScreen(tester);
    });

    testWidgets('Failed full refresh retains last available verified index', (tester) async {
      await start(tester);
      failRoots = true;
      notices.add(const StorageChangeNotice());
      await ready(tester, () => find.textContaining('Could not refresh Phone Storage.').evaluate().isNotEmpty);
      expect(pdfUris(tester), [one]);
      await disposeScreen(tester);
    });

    for (final failed in [false, true]) {
      testWidgets('Incomplete or failed MediaStore uses granted SAF tree without broad scanning: $failed', (tester) async {
        roots = [{'uri': cloud, 'name': 'Cloud'}];
        complete = false;
        failIndex = failed;
        tree[cloud] = [
          {'uri': 'content://fixture/cloud/policy', 'name': 'Cloud policy.pdf', 'isDirectory': false, 'size': 512},
          {'uri': 'content://fixture/cloud/folder', 'name': 'Nested', 'isDirectory': true},
        ];
        tree['content://fixture/cloud/folder'] = [
          {'uri': 'content://fixture/cloud/folder/invoice', 'name': 'Invoice.pdf', 'isDirectory': false, 'size': 256},
        ];
        await start(tester);
        expect(pdfUris(tester), unorderedEquals(['content://fixture/cloud/policy',
          'content://fixture/cloud/folder/invoice']));
        expect(count('listDirectory'), greaterThanOrEqualTo(3));
        expect(await db.query('documents'), isEmpty);
        await disposeScreen(tester);
      });
    }

    testWidgets('Denied Android all-files permission retains explicitly granted SAF location', (tester) async {
      allowed = false;
      roots = [{'uri': cloud, 'name': 'Cloud'}];
      tree[cloud] = [{'uri': 'content://fixture/cloud/policy', 'name': 'Granted.pdf',
        'isDirectory': false, 'size': 200}];
      await mountPhone(tester, screen());
      await ready(tester, () => pdfUris(tester).contains('content://fixture/cloud/policy'));
      await tick(tester);
      expect(count('queryPhonePdfIndex'), 0);
      expect(count('requestAllFilesAccess'), 0);
      expect(pdfUris(tester), ['content://fixture/cloud/policy']);
      await disposeScreen(tester);
    });

    for (final selected in [false, true]) {
      testWidgets('iOS Phone requests only explicit Files folder and respects cancellation: $selected', (tester) async {
        roots = [];
        selectedIos = selected ? cloud : null;
        tree[cloud] = [{'uri': 'content://fixture/cloud/policy', 'name': 'Files policy.pdf',
          'isDirectory': false, 'size': 200}];
        await mountPhone(tester, screen(ios: true));
        await ready(tester, () => count('choosePhoneFolder') == 1 && !browser(tester).isLoading);
        await tick(tester);
        expect(browser(tester).rootName, 'Files');
        expect(count('hasAllFilesAccess'), 0);
        expect(count('queryPhonePdfIndex'), 0);
        expect(pdfUris(tester), selected ? ['content://fixture/cloud/policy'] : <String>[]);
        expect(await db.query('documents'), isEmpty);
        await disposeScreen(tester);
      });
    }

    Future<void> startSearch(WidgetTester tester, {String term = 'Policy'}) async {
      final prefs = await SharedPreferences.getInstance();
      for (final key in HomeSections.keys) {
        await prefs.setBool(HomeSections.prefix + key, false);
      }
      await mountPhone(tester, screen(phoneOnly: false));
      final search = find.byKey(const ValueKey('tour-home-search'));
      await ready(tester, () => search.evaluate().length == 1);
      await tester.enterText(search, term);
      await ready(tester, () => count('queryPhonePdfIndex') > 0 &&
          prefs.getString(cacheKey) != null);
      await tick(tester);
      final phoneTab = find.byKey(const ValueKey('home-search-phone-tab'));
      await ready(tester, () => phoneTab.evaluate().length == 1);
      await tester.tap(phoneTab);
      await tick(tester);
    }

    Finder phoneRow(String uri) => find.byKey(ValueKey('home-phone-pdf-$uri'));

    Future<void> hold(WidgetTester tester, String uri) async {
      await ready(tester, () => phoneRow(uri).evaluate().length == 1);
      await tester.ensureVisible(phoneRow(uri));
      await tester.longPress(phoneRow(uri));
      await tick(tester);
    }

    void prepareOriginal() {
      final source = File('${root.path}/phone-move-audit-source.pdf')
        ..writeAsStringSync('%PDF-1.4 source remains unchanged unless verified move');
      providerFiles[one] = source;
      final target = File('${root.path}/phone-move-audit-target.pdf');
      if (target.existsSync()) target.deleteSync();
      tree[primary] = [
        {'name': 'Destination', 'uri': cloud, 'isDirectory': true},
      ];
      tree[cloud] = [];
    }

    testWidgets('Home Phone search uses all name terms and clears selection on source switch', (tester) async {
      rows.add(pdf(two, 'Policy two.pdf', path: 'Internal/Other'));
      rows.add(pdf('content://fixture/invoice', 'Invoice.pdf'));
      await startSearch(tester, term: 'policy one');
      expect(phoneRow(one), findsOneWidget);
      expect(phoneRow(two), findsNothing);
      expect(phoneRow('content://fixture/invoice'), findsNothing);
      await hold(tester, one);
      expect(find.text('1 selected'), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('home-search-grid-tab')));
      expect(find.byKey(const ValueKey('home-phone-search-selection-toolbar')), findsNothing);
      await tap(tester, find.byKey(const ValueKey('home-search-phone-tab')));
      expect(phoneRow(one), findsOneWidget);
      expect(find.text('1 selected'), findsNothing);
      await tap(tester, find.byTooltip('Clear search'));
      await tick(tester);
      expect(find.byKey(const ValueKey('home-search-phone-tab')), findsNothing);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone selection selects all matches and toggles individual row without touching files', (tester) async {
      rows.add(pdf(two, 'Policy two.pdf'));
      await startSearch(tester);
      await hold(tester, one);
      await tap(tester, find.byTooltip('Select all'));
      expect(find.text('2 selected'), findsOneWidget);
      await tap(tester, phoneRow(two));
      expect(find.text('1 selected'), findsOneWidget);
      await tap(tester, find.byTooltip('Select all'));
      expect(find.text('2 selected'), findsOneWidget);
      await tap(tester, find.byTooltip('Clear all selection'));
      expect(find.byKey(const ValueKey('home-phone-search-selection-toolbar')), findsNothing);
      expect(count('deletePdf'), 0);
      expect(count('copyPdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone details and location display exact source and do not change metadata', (tester) async {
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'File Location');
      expect(find.text('Internal/Download'), findsOneWidget);
      await tap(tester, find.text('Close'));
      await action(tester, 'Policy one.pdf', 'Details');
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('Policy one.pdf'), findsWidgets);
      await tap(tester, find.text('Close'));
      expect(count('copyPdf'), 0);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone open dispatch records recent identity without creating a Grid PDF', (tester) async {
      await startSearch(tester);
      await tap(tester, phoneRow(one));
      final prefs = await SharedPreferences.getInstance();
      await ready(tester, () => (prefs.getStringList(PhoneRecentHistory.storageKey) ?? []).any((x) => x.contains(one)));
      expect(count('openPdf'), 1);
      expect(calls.singleWhere((c) => c.method == 'openPdf').arguments, {'uri': one});
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone failed chooser never adds a recent or Grid record', (tester) async {
      allowOpen = false;
      await startSearch(tester);
      await tap(tester, phoneRow(one));
      await ready(tester, () => find.textContaining('Could not open Policy one.pdf:').evaluate().isNotEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList(PhoneRecentHistory.storageKey) ?? [], isEmpty);
      expect(count('openPdf'), 1);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone star toggles the same native URI without importing it', (tester) async {
      await startSearch(tester);
      final prefs = await SharedPreferences.getInstance();
      await action(tester, 'Policy one.pdf', 'Add to Star');
      await ready(tester, () => (prefs.getStringList(PhoneStarRepository.storageKey) ?? []).any((x) => x.contains(one)));
      await action(tester, 'Policy one.pdf', 'Remove from Star');
      await ready(tester, () => (prefs.getStringList(PhoneStarRepository.storageKey) ?? []).isEmpty);
      expect(count('copyPdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    // These actions deliberately show a busy indicator until a dialog choice
    // or filesystem operation finishes. Pump real I/O and wait for the
    // expected result, not for all animations to become idle.
    Future<void> bulkTap(WidgetTester tester, Finder finder) async {
      await ready(tester, () => finder.evaluate().length == 1);
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tick(tester, cycles: 10);
    }

    testWidgets('Home Phone bulk share denies missing provider file without deleting originals or clearing selection', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      rejectCopy = true;
      await startSearch(tester);
      final bytes = providerFiles[one]!.readAsBytesSync();
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Share selected'));
      await ready(tester, () => find.textContaining('Could not complete selected Phone PDF action:').evaluate().isNotEmpty);
      expect(find.text('2 selected'), findsOneWidget);
      expect(providerFiles[one]!.readAsBytesSync(), bytes);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone bulk trash cancellation retains both selected sources', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      await startSearch(tester);
      final bytes = providerFiles[one]!.readAsBytesSync();
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Move selected to Recycle Bin'));
      await waitFor(tester, find.byType(AlertDialog));
      await bulkTap(tester, find.text('Cancel'));
      expect(find.text('2 selected'), findsOneWidget);
      expect(providerFiles[one]!.readAsBytesSync(), bytes);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone bulk move opens one destination chooser and cancel keeps selection', (tester) async {
      rows.add(pdf(two, 'Policy two.pdf'));
      await startSearch(tester);
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Move selected'));
      await waitFor(tester, find.text('Choose Phone or Grid Storage'));
      await bulkTap(tester, find.byTooltip('Cancel'));
      expect(find.text('2 selected'), findsOneWidget);
      expect(count('copyPdf'), 0);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    for (final outcome in ['verified', 'checksum mismatch', 'delete denied']) {
      testWidgets('Phone physical move uses verified destination and preserves original on failure: $outcome', (tester) async {
        prepareOriginal();
        corruptCopy = outcome == 'checksum mismatch';
        rejectDelete = outcome == 'delete denied';
        final source = providerFiles[one]!;
        final bytes = source.readAsBytesSync();
        await startSearch(tester);
        await action(tester, 'Policy one.pdf', 'Move');
        await tap(tester, find.text('Internal'));
        await tap(tester, find.text('Destination'));
        await bulkTap(tester, find.text('Move here'));
        if (outcome == 'verified') {
          await ready(tester, () => !source.existsSync() && phoneRow(one).evaluate().isEmpty);
          expect(providerFiles[movedUri]!.readAsBytesSync(), bytes);
          expect(count('deletePdf'), 1);
        } else {
          await ready(tester, () => find.textContaining('Phone PDF was not moved:').evaluate().isNotEmpty);
          expect(source.readAsBytesSync(), bytes);
          expect(phoneRow(one), findsOneWidget);
          if (outcome == 'checksum mismatch') {
            expect(providerFiles.containsKey(movedUri), isFalse);
            expect(calls.lastWhere((c) => c.method == 'deletePdf').arguments, {'uri': movedUri});
          } else {
            expect(providerFiles[movedUri]!.readAsBytesSync(), bytes);
            expect(calls.lastWhere((c) => c.method == 'deletePdf').arguments, {'uri': one});
          }
        }
        expect(await db.query('documents'), isEmpty);
        await tick(tester);
        await disposeScreen(tester);
      });
    }

    testWidgets('Home Phone bulk move verifies source removal and reports failed second PDF independently', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await startSearch(tester);
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Move selected'));
      await bulkTap(tester, find.text('Internal'));
      await bulkTap(tester, find.text('Destination'));
      await bulkTap(tester, find.text('Move here'));
      await ready(tester, () => !source.existsSync() &&
          find.textContaining('1 Phone PDFs were kept in their original folders.').evaluate().isNotEmpty);
      expect(providerFiles[movedUri]!.readAsBytesSync(), bytes);
      expect(phoneRow(two), findsOneWidget);
      expect(phoneRow(one), findsNothing);
      expect(count('deletePdf'), 1);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Confirmed Phone recycle archives verified bytes with original folder provenance before removing source', (tester) async {
      prepareOriginal();
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'Delete');
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => !source.existsSync());
      await tick(tester);
      final record = (await db.query('documents')).single;
      expect(record['deleted_at'], isNotNull);
      expect(record['source'], 'phone_storage_recycle_bin');
      expect(File(record['storage_uri'] as String).readAsBytesSync(), bytes);
      final origin = (jsonDecode(record['metadata_json'] as String) as Map)['phoneTrashOrigin'] as Map;
      expect(origin['sourceUri'], one);
      expect(origin['folderPath'], 'Internal/Download');
      expect(origin['rootUri'], primary);
      expect(count('deletePdf'), 1);
      await disposeScreen(tester);
    });

    testWidgets('Phone recycle provider deletion denial keeps source and independent archive', (tester) async {
      prepareOriginal();
      rejectDelete = true;
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'Delete');
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => find.textContaining('Could not safely move PDF to Recycle Bin').evaluate().isNotEmpty);
      expect(source.readAsBytesSync(), bytes);
      final record = (await db.query('documents')).single;
      expect(record['deleted_at'], isNotNull);
      expect(File(record['storage_uri'] as String).readAsBytesSync(), bytes);
      expect(count('deletePdf'), 1);
      await disposeScreen(tester);
    });

    testWidgets('Phone recycle fails closed on inaccessible original folder', (tester) async {
      prepareOriginal();
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await startSearch(tester);
      roots = [];
      await action(tester, 'Policy one.pdf', 'Delete');
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => find.textContaining('Original Phone storage is not accessible').evaluate().isNotEmpty);
      expect(source.readAsBytesSync(), bytes);
      expect(count('deletePdf'), 0);
      expect(await db.query('documents'), isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Phone bulk recycle archives accessible original and keeps failed second PDF', (tester) async {
      prepareOriginal();
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      rows.add(pdf(two, 'Policy two.pdf'));
      await startSearch(tester);
      await hold(tester, one);
      await bulkTap(tester, find.byTooltip('Select all'));
      await bulkTap(tester, find.byTooltip('Move selected to Recycle Bin'));
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => !source.existsSync() && find.textContaining('1 Phone PDF originals were kept safely.').evaluate().isNotEmpty);
      final record = (await db.query('documents')).single;
      expect(record['deleted_at'], isNotNull);
      expect(File(record['storage_uri'] as String).readAsBytesSync(), bytes);
      expect(phoneRow(two), findsOneWidget);
      expect(phoneRow(one), findsNothing);
      expect(count('deletePdf'), 1);
      await disposeScreen(tester);
    });

    for (final denied in [false, true]) {
      testWidgets('Phone to Grid import verifies archive and handles source deletion result: $denied', (tester) async {
        prepareOriginal();
        rejectDelete = denied;
        final source = providerFiles[one]!;
        final bytes = source.readAsBytesSync();
        await startSearch(tester);
        await action(tester, 'Policy one.pdf', 'Move to Grid');
        await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(FilledButton, 'Move')));
        await ready(tester, () => count('deletePdf') > 0);
        await tick(tester, cycles: 30);
        final record = (await db.query('documents')).single;
        expect(record['deleted_at'], isNull);
        expect(File(record['storage_uri'] as String).readAsBytesSync(), bytes);
        expect(source.existsSync(), denied);
        if (denied) {
          expect(source.readAsBytesSync(), bytes);
          expect(find.textContaining('moves not confirmed'), findsWidgets);
        }
        await disposeScreen(tester);
      });
    }

    testWidgets('Existing Grid duplicate prevents removal of Phone original', (tester) async {
      prepareOriginal();
      final source = providerFiles[one]!;
      final bytes = source.readAsBytesSync();
      await tester.runAsync(() => DocumentRepository().importScannedPdf(source, displayName: 'Existing Grid policy'));
      final before = await db.query('documents');
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'Move to Grid');
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(FilledButton, 'Move')));
      await ready(tester, () => find.textContaining('This PDF already exists in Grid.').evaluate().isNotEmpty);
      expect(await db.query('documents'), before);
      expect(source.readAsBytesSync(), bytes);
      expect(count('deletePdf'), 0);
      await disposeScreen(tester);
    });

    testWidgets('Star follows verified physical move without retaining stale locator', (tester) async {
      prepareOriginal();
      await startSearch(tester);
      await action(tester, 'Policy one.pdf', 'Add to Star');
      final prefs = await SharedPreferences.getInstance();
      await ready(tester, () => (prefs.getStringList(PhoneStarRepository.storageKey) ?? []).any((x) => x.contains(one)));
      await action(tester, 'Policy one.pdf', 'Move');
      await bulkTap(tester, find.text('Internal'));
      await bulkTap(tester, find.text('Destination'));
      await bulkTap(tester, find.text('Move here'));
      await ready(tester, () => (prefs.getStringList(PhoneStarRepository.storageKey) ?? []).any((x) => x.contains(movedUri)));
      final record = jsonDecode(prefs.getStringList(PhoneStarRepository.storageKey)!.single) as Map;
      expect(record['uri'], movedUri);
      expect(record['folderPath'], 'Internal/Destination');
      expect(providerFiles[movedUri]!.existsSync(), isTrue);
      expect(await db.query('documents'), isEmpty);
      await tick(tester);
      await disposeScreen(tester);
    });

    Future<void> startHomePhone(WidgetTester tester, {bool duplicates = false}) async {
      final prefs = await SharedPreferences.getInstance();
      for (final key in HomeSections.keys) {
        await prefs.setBool(HomeSections.prefix + key, duplicates && key == 'duplicates');
      }
      await HomeSections.load();
      await mountPhone(tester, screen(phoneOnly: false));
      await ready(tester, () => count('queryPhonePdfIndex') > 0 && prefs.getString(cacheKey) != null);
      await tick(tester);
    }

    Future<void> phoneRecent(WidgetTester tester) async {
      final card = find.byKey(const ValueKey('tour-recent'));
      await ready(tester, () => card.evaluate().length == 1);
      await bulkTap(tester, find.descendant(of: card, matching: find.text('Phone')));
      await tick(tester);
    }


    testWidgets('Fresh Android install displays unindexed WhatsApp PDF in Phone without importing it', (tester) async {
      final shared=Directory('${root.path}/whatsapp-phone-volume')..createSync();
      final file=File('${shared.path}/Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Documents/Received policy.pdf');
      file.parent.createSync(recursive:true);
      File('${file.parent.path}/.nomedia').writeAsStringSync('');
      file.writeAsStringSync('%PDF-1.4 received policy');
      roots=[{'uri':shared.uri.toString(),'name':'Internal'}];
      rows=[];
      await start(tester);
      expect(pdfUris(tester),[file.uri.toString()]);
      expect(browser(tester).entries.single['name'],'Received policy.pdf');
      expect(browser(tester).entries.single['sizeBytes'],file.lengthSync());
      expect(count('listDirectory'),0);
      expect(file.readAsStringSync(),'%PDF-1.4 received policy');
      expect(await db.query('documents'),isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home discovers WhatsApp Business download on resume even with unchanged MediaStore generation', (tester) async {
      final shared=Directory('${root.path}/whatsapp-home-volume')..createSync();
      roots=[{'uri':shared.uri.toString(),'name':'Internal'}];
      final file=File('${shared.path}/Android/media/com.whatsapp.w4b/WhatsApp Business/Media/WhatsApp Business Documents/Business policy.pdf');
      file.parent.createSync(recursive:true);
      File('${file.parent.path}/.nomedia').writeAsStringSync('');
      await startHomePhone(tester);
      final initial=count('queryPhonePdfIndex');
      // The marker already exists; the PDF arrives during the inactive interval.
      file.writeAsStringSync('%PDF-1.4 business');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await ready(tester,()=>count('queryPhonePdfIndex')>initial);
      await tick(tester,cycles:35);
      await bulkTap(tester,find.text('Phone PDFs'));
      await ready(tester,()=>find.byType(PhoneStorageBrowserScreen).evaluate().length==1);
      expect(pdfUris(tester),unorderedEquals([one,file.uri.toString()]));
      expect(file.readAsStringSync(),'%PDF-1.4 business');
      expect(await db.query('documents'),isEmpty);
      await disposeScreen(tester);
    });

    testWidgets('Home Phone metric opens real indexed browser without starting another full scan', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      await startHomePhone(tester);
      final scans = count('queryPhonePdfIndex');
      await bulkTap(tester, find.text('Phone PDFs'));
      await ready(tester, () => find.byType(PhoneStorageBrowserScreen).evaluate().length == 1);
      expect(pdfUris(tester), unorderedEquals([one, two]));
      expect(count('queryPhonePdfIndex'), scans);
      expect(await db.query('documents'), isEmpty);
      await tester.pageBack();
      await tick(tester);
      expect(find.byType(PhoneStorageBrowserScreen), findsNothing);
      expect(providerFiles[one]!.existsSync(), isTrue);
      await disposeScreen(tester);
    });

    for (final result in ['cancel', 'unreadable', 'verified']) {
      testWidgets('Restored Phone reference requires explicit verified relink: $result', (tester) async {
        prepareOriginal();
        final original = providerFiles[one]!;
        final bytes = original.readAsBytesSync();
        final record = {'uri': 'content://old-device/policy', 'name': 'Old policy.pdf',
          'referenceId': 'portable-policy', 'openedAt': stamp};
        await PhonePortableState.restoreAsPending({
          'format': PhonePortableState.format, 'version': PhonePortableState.version,
          'stars': [record], 'recent': [record],
        });
        await startHomePhone(tester);
        await phoneRecent(tester);
        final pending = find.byKey(const ValueKey('phone-recent-missing://phone-reference/portable-policy'));
        await ready(tester, () => pending.evaluate().length == 1);
        await bulkTap(tester, pending);
        await ready(tester, () => find.text('Re-link Phone PDF').evaluate().length == 1);
        final dialog = find.byType(AlertDialog);
        final field = find.descendant(of: dialog, matching: find.byType(TextField));
        await tester.enterText(field, 'no match');
        await tick(tester);
        expect(find.descendant(of: dialog, matching: find.text('Policy one.pdf')), findsNothing);
        await tester.enterText(field, 'policy one');
        await tick(tester);
        if (result == 'cancel') {
          await bulkTap(tester, find.descendant(of: dialog, matching: find.text('Cancel')));
        } else {
          if (result == 'unreadable') providerFiles.remove(one);
          await bulkTap(tester, find.descendant(of: dialog, matching: find.text('Policy one.pdf')));
        }
        await tick(tester, cycles: 30);
        if (result == 'verified') {
          expect(await PhonePortableState.pending(), isEmpty);
          expect((await PhoneStarRepository.list()).single['uri'], one);
          final prefs = await SharedPreferences.getInstance();
          final recent = prefs.getStringList(PhoneRecentHistory.storageKey)!;
          expect(recent.any((r) => (jsonDecode(r) as Map)['uri'] == one), isTrue);
          expect(pending, findsNothing);
          expect(count('sha256Pdf'), greaterThan(0));
        } else {
          expect((await PhonePortableState.pending()).single['referenceId'], 'portable-policy');
          expect((await PhoneStarRepository.list()).single['needsRelinking'], isTrue);
          if (result == 'unreadable') {
            expect(find.textContaining('Could not reconnect the PDF'), findsOneWidget);
          }
        }
        expect(original.readAsBytesSync(), bytes);
        expect(count('deletePdf'), 0);
        expect(await db.query('documents'), isEmpty);
        await disposeScreen(tester);
      });
    }

    testWidgets('Home Phone Recent bulk archive removes only verified source and keeps inaccessible one', (tester) async {
      prepareOriginal();
      rows.add(pdf(two, 'Policy two.pdf'));
      final original = providerFiles[one]!;
      final bytes = original.readAsBytesSync();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(PhoneRecentHistory.storageKey, [
        jsonEncode({'uri': one, 'name': 'Policy one.pdf', 'openedAt': stamp, 'folderPath': 'Internal/Download'}),
        jsonEncode({'uri': two, 'name': 'Policy two.pdf', 'openedAt': stamp, 'folderPath': 'Internal/Download'}),
      ]);
      await startHomePhone(tester);
      await phoneRecent(tester);
      final tile = find.byKey(const ValueKey('phone-recent-content://media/external_primary/file/1'));
      await ready(tester, () => tile.evaluate().length == 1);
      await tester.longPress(tile);
      await tick(tester);
      await bulkTap(tester, find.text('Select all'));
      await bulkTap(tester, find.text('Delete'));
      await bulkTap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.text('Move to recycle bin')));
      await ready(tester, () => !original.existsSync());
      await tick(tester, cycles: 35);
      final archive = (await db.query('documents')).single;
      expect(archive['deleted_at'], isNotNull);
      expect(File(archive['storage_uri'] as String).readAsBytesSync(), bytes);
      expect(count('deletePdf'), 1);
      expect((prefs.getStringList(PhoneRecentHistory.storageKey) ?? []).any((r) => (jsonDecode(r) as Map)['uri'] == one), isFalse);
      expect((prefs.getStringList(PhoneRecentHistory.storageKey) ?? []).any((r) => (jsonDecode(r) as Map)['uri'] == two), isTrue);
      await disposeScreen(tester);
    });

    testWidgets('Actual Home duplicate callback re-verifies Grid and Phone copies before recycling Grid', (tester) async {
      prepareOriginal();
      final external = providerFiles[one]!;
      final bytes = external.readAsBytesSync();
      await insertPdf('duplicate-grid', 'Grid duplicate');
      final grid = File('${root.path}/duplicate-grid.pdf')..writeAsBytesSync(bytes);
      await db.update('documents', {'size_bytes': bytes.length}, where: 'id = ?', whereArgs: ['duplicate-grid']);
      rows = [pdf(one, 'Policy one.pdf')..['sizeBytes'] = bytes.length];
      const duplicateChannel = MethodChannel('docsgrid/duplicates');
      var verified = 0;
      messenger.setMockMethodCallHandler(duplicateChannel, (call) async {
        final args = call.arguments as Map;
        final uri = args['uri'] as String;
        final file = uri == one ? external : uri == grid.path ? grid : null;
        if (file == null || !file.existsSync()) throw PlatformException(code: 'NOT_FOUND');
        if (args['hash'] == true) verified++;
        return {'identity': file.path, 'revision': file.lastModifiedSync().millisecondsSinceEpoch.toString(),
          'size': file.lengthSync(), if (args['hash'] == true) 'digest': sha256.convert(file.readAsBytesSync()).toString()};
      });
      addTearDown(() => messenger.setMockMethodCallHandler(duplicateChannel, null));
      await db.execute('DROP TABLE IF EXISTS duplicate_hash_cache_v1');
      await db.execute('DROP TABLE IF EXISTS duplicate_saved_groups_v1');
      await db.execute('DROP TABLE IF EXISTS duplicate_scan_state_v1');
      await startHomePhone(tester, duplicates: true);
      final card = find.byKey(const ValueKey('home-duplicate-files-card'));
      await bulkTap(tester, card);
      final gridTile = find.byKey(ValueKey('duplicate-copy-${grid.path}'));
      await ready(tester, () => gridTile.evaluate().length == 1);
      Future<void> menu(Finder row, String label) async {
        await bulkTap(tester, find.descendant(of: row, matching: find.byType(PopupMenuButton<String>)));
        await bulkTap(tester, find.text(label));
      }
      await menu(gridTile, 'File location');
      await ready(tester, () => find.text('File Location').evaluate().length == 1);
      await bulkTap(tester, find.text('Close'));
      await menu(gridTile, 'Details');
      await ready(tester, () => find.text('Full PDF name').evaluate().length == 1);
      await bulkTap(tester, find.text('Close'));
      await menu(gridTile, 'Move to Recycle Bin');
      await bulkTap(tester, find.text('Verify and move'));
      await ready(tester, () => find.text('No verified duplicate groups in this view.').evaluate().isNotEmpty);
      final saved = (await db.query('documents')).single;
      expect(saved['id'], 'duplicate-grid');
      expect(saved['deleted_at'], isNotNull);
      expect(grid.readAsBytesSync(), bytes);
      expect(external.readAsBytesSync(), bytes);
      expect(verified, greaterThanOrEqualTo(6));
      expect(count('deletePdf'), 0);
      await tick(tester);
      await disposeScreen(tester);
    });

  });

}
