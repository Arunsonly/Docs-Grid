import 'dart:io';

import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/core/database/document_defaults.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/documents/data/home_organization_repository.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/main.dart' show DocsGridHome;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:docs_grid/core/storage/storage_information_screen.dart';
import 'package:docs_grid/features/about/about_docsgrid_screen.dart';
import 'package:docs_grid/features/categories/presentation/categories_screen.dart';
import 'package:docs_grid/features/documents/presentation/document_expiry_screen.dart';
import 'package:docs_grid/features/documents/presentation/document_profile_screen.dart';
import 'package:docs_grid/features/documents/presentation/documents_screen.dart';
import 'package:docs_grid/features/documents/presentation/duplicate_files_screen.dart';
import 'package:docs_grid/features/documents/presentation/home_customisation_screen.dart';
import 'package:docs_grid/features/documents/presentation/organization_browser_screen.dart';
import 'package:docs_grid/features/documents/presentation/phone_storage_browser_screen.dart';
import 'package:docs_grid/features/documents/presentation/smart_collections_screen.dart';
import 'package:docs_grid/features/folders/presentation/folders_screen.dart';
import 'package:docs_grid/features/history/presentation/history_screen.dart';
import 'package:docs_grid/features/reminders/presentation/reminders_screen.dart';
import 'package:docs_grid/features/tools/document_tools_screen.dart';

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
    root = Directory(await (await Directory.systemTemp.createTemp('docsgrid_screen_matrix_')).resolveSymbolicLinks());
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

  final screens = <String, Widget Function()>{
    'Home': () => const DocumentsScreen(),
    'Phone': () => PhoneStorageBrowserScreen(rootName: 'Internal', entries: const [],
        onOpenPdf: (_, _) async {}),
    'Grid': () => const FoldersScreen(),
    'About': () => const AboutDocsGridScreen(),
    'Categories': () => const CategoriesScreen(),
    'Tags': () => const CategoriesScreen(tagsOnly: true),
    'Expiry': () => const DocumentExpiryScreen(),
    'Profile': () => DocumentProfileScreen(document: DocumentRecord(
      id: 'policy', name: 'Vehicle insurance renewal', storagePath: '${root.path}/policy.pdf',
      sizeBytes: 100, createdAt: DateTime.utc(2026), isFavorite: false)),
    'Duplicates': () => DuplicateFilesScreen(phoneEntries: () => [], indexReady: () => false,
        indexEpoch: () => 'audit', onOpen: (_) async {}, onLocation: (_) async {},
        onDetails: (_) async {}, onTrash: (_, _, _) async => false),
    'Customisation': () => const HomeCustomisationScreen(),
    for (final section in OrganizationSection.values)
      'Organization ${section.name}': () => OrganizationBrowserScreen(
        section: section, onManage: (_) async {}, onOpen: (_) async {},
        onAction: (_, _) async {}, onBulkAction: (_, _) async {}),
    'Collections': () => const SmartCollectionsScreen(),
    'History': () => const HistoryScreen(),
    'Reminders': () => const RemindersScreen(),
    'Backup': () => const DocumentToolsScreen(),
    'Storage': () => StorageInformationScreen(locationsForTesting: () async => {}),
    'Shell': () => DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}),
  };

  for (final entry in screens.entries) {
    testWidgets('Screen matrix / ${entry.key}', (tester) async {
      await tester.runAsync(() => insertPdf('policy', 'Vehicle insurance renewal'));
      final view = tester.view;
      view.devicePixelRatio = 1;
      addTearDown(view.resetPhysicalSize);
      addTearDown(view.resetDevicePixelRatio);
      final screen = entry.value();
      // Resize the same route to exercise retained state and layout updates.
      for (final size in [const Size(390, 844), const Size(340, 740), const Size(740, 340)]) {
        view.physicalSize = size;
        final compact = size.width < 360;
        await tester.pumpWidget(MaterialApp(
          theme: compact ? ThemeData.dark() : ThemeData.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: TextScaler.linear(compact ? 1.25 : 1)),
            child: child!),
          home: screen,
        ));
        for (var i = 0; i < 4; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(tester.takeException(), isNull, reason: '${entry.key} at $size');
        expect(find.byType(screen.runtimeType), findsWidgets);
        expect(find.byType(Scaffold), findsWidgets);
        expect(find.byType(ErrorWidget), findsNothing);
        final controls = find.byWidgetPredicate((w) =>
          w is ButtonStyleButton || w is IconButton || w is ListTile ||
          w is Checkbox || w is Switch || w is TextField).hitTestable();
        final labels = <String>[];
        for (final element in controls.evaluate()) {
          final control = element.widget;
          final texts = find.descendant(of: find.byWidget(control), matching: find.byType(Text));
          final label = tester.widgetList<Text>(texts).map((w) => w.data ?? '').join(' ');
          labels.add(control is IconButton ? control.tooltip ?? 'IconButton' :
              label.isEmpty ? control.runtimeType.toString() : label);
        }
        debugPrint('UI inventory ${entry.key} $size $labels');
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
    });
  }
}
