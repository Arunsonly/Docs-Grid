import 'dart:io';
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

}
