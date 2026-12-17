import 'dart:convert';
import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'dart:io';

import 'package:docs_grid/core/security/app_lock.dart';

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
import 'package:docs_grid/features/documents/presentation/quick_access_card.dart';
import 'package:docs_grid/features/tools/backup_chain.dart';
import 'package:docs_grid/features/tools/document_tools_screen.dart';
import 'package:docs_grid/features/tools/document_tools_service.dart';

class _ArchiveProbe extends DocumentToolsService {
  bool available = false;

  @override
  Future<List<BackupChainUsage>> manualBackupUsage() async {
    if (!available) throw StateError('Folder inaccessible');
    return const [];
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
    final typeface = Platform.environment['DEF_FONT'];
    if (typeface != null) {
      for (final family in ['Roboto', 'AuditSans']) {
        final loader = FontLoader(family)
          ..addFont(Future.value(ByteData.sublistView(File(typeface).readAsBytesSync())));
        await loader.load();
      }
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    }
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
    SharedPreferences.setMockInitialValues({'docsgrid_restore_prompt_shown': true});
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
    'App Lock': () => const AppLockScreen(),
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
          home: screen is DocumentsScreen || screen is FoldersScreen ||
                  screen is CategoriesScreen || screen is DocumentToolsScreen
              ? Scaffold(body: screen) : screen,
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

  Future<void> settleData(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(t.takeException(), isNull);
  }

  Future<void> press(WidgetTester t, Finder target) async {
    await t.ensureVisible(target);
    await t.pumpAndSettle();
    expect(target.hitTestable(), findsOneWidget);
    await t.tap(target);
    await settleData(t);
  }


  for (final entry in screens.entries) {
    for (final config in [
      (320.0, 660.0, 1.5, Brightness.dark),
      (800.0, 360.0, 1.2, Brightness.light),
      (768.0, 1024.0, 0.85, Brightness.light),
      (390.0, 844.0, 1.0, Brightness.light),
    ]) {
      testWidgets('DEF matrix ${entry.key} ${config.$1}', (tester) async {
        await tester.runAsync(() => insertPdf('policy', 'Vehicle insurance renewal'));
        final view = tester.view;
        const storage = MethodChannel('docsgrid/storage');
        messenger.setMockMethodCallHandler(storage, (call) async {
          if (call.method == 'consumeSharedPdfs') return <Object?>[];
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
        final ratio = Platform.environment.containsKey('DEF_FONT') ? 2.0 : 1.0;
        view.devicePixelRatio = ratio;
        view.physicalSize = Size(config.$1, config.$2) * ratio;
        addTearDown(view.resetPhysicalSize);
        addTearDown(view.resetDevicePixelRatio);
        final screen = entry.value();
        final key = GlobalKey();

        await tester.pumpWidget(RepaintBoundary(key: key, child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
              useMaterial3: true,
              colorScheme: ColorScheme.fromSeed(
                seedColor: config.$4 == Brightness.light ? const Color(0xFF2457C5) : const Color(0xFF8EA9FF),
                brightness: config.$4),
              scaffoldBackgroundColor: config.$4 == Brightness.light ? const Color(0xFFF6F7FB) : null,
              cardTheme: config.$4 == Brightness.light ? const CardThemeData(color: Colors.white) : null,
              fontFamily: Platform.environment.containsKey('DEF_FONT') ? 'AuditSans' : null),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(config.$3)),
            child: child!),
          home: screen is DocumentsScreen || screen is FoldersScreen ||
                  screen is CategoriesScreen || screen is DocumentToolsScreen
              ? Scaffold(body: screen) : screen,
        )));
        await settleData(tester);
        expect(find.byType(screen.runtimeType), findsWidgets);
        expect(find.byType(ErrorWidget), findsNothing);
        final out = Platform.environment['DEF_OUT'];
        if (out != null) {
          final id = '${entry.key}-${config.$1.toInt()}';
          final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          await tester.runAsync(() async {
            final image = await boundary.toImage(pixelRatio: ratio);
            final data = await image.toByteData(format: ui.ImageByteFormat.png);
            File('$out/$id.png').writeAsBytesSync(data!.buffer.asUint8List());
            image.dispose();
          });
          // Flutter's heuristic can choose antialiased edge pixels from a
          // merged icon + label. Preserve text bounds and actual paint color
          // so a warning can be checked against the captured background.
          if (ratio > 1) {
            final labels = <Map<String, Object>>[];
            for (final element in find.byType(RichText).evaluate()) {
              final span = (element.widget as RichText).text;
              final color = span.style?.color;
              final render = element.renderObject;
              if (color == null || render is! RenderBox || !render.hasSize) continue;
              final bounds = render.localToGlobal(Offset.zero) & render.size;
              labels.add({
                'label': span.toPlainText(),
                'color': color.toARGB32(),
                'bounds': [bounds.left, bounds.top, bounds.right, bounds.bottom]
                    .map((v) => (v * ratio).round()).toList(),
              });
            }
            File('$out/$id.json').writeAsStringSync(jsonEncode(labels));
          }
          if (config.$1 == 390 || config.$1 == 320) {
            for (final check in [labeledTapTargetGuideline, androidTapTargetGuideline, textContrastGuideline]) {
              final result = await check.evaluate(tester);
              if (check != textContrastGuideline) {
                expect(result.passed, isTrue, reason: result.reason);
              }
              if (!result.passed) debugPrint('DEF guideline $id ${check.runtimeType} ${result.reason}');
            }
          }
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('DEF keyboard on a compact category dialog saves a single row', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(340, 640);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetViewInsets);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: CategoriesScreen(categoriesOnly: true))));
    await settleData(t);
    await press(t, find.text('Add'));
    t.view.viewInsets = const FakeViewPadding(bottom: 310);
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'DEF renewal');
    final save = find.text('Save');
    await t.ensureVisible(save);
    await t.pumpAndSettle();
    expect(t.getBottomRight(save).dy, lessThanOrEqualTo(330));
    await press(t, save);
    t.view.resetViewInsets();
    await settleData(t);
    expect(find.text('DEF renewal'), findsOneWidget);
    expect(await t.runAsync(() => db.rawQuery('PRAGMA integrity_check')), [{'integrity_check': 'ok'}]);
    expect(await t.runAsync(() => db.rawQuery('PRAGMA foreign_key_check')), isEmpty);
  });

  testWidgets('DEF Phone loading, search, rapid open and retry with long title', (t) async {
    final pending = Completer<void>();
    var opens = 0;
    const title = 'Underwriting guidelines and policy endorsements 2026-27.pdf';
    Widget phone(bool loading) => MaterialApp(home: Scaffold(body: PhoneStorageBrowserScreen(
      rootName: 'Internal', embedded: true, isLoading: loading,
      entries: loading ? const [] : const [
        {'name': title, 'uri':'content://audit/1', 'folderPath':'Internal/ad', 'sizeBytes': 90},
      ],
      onOpenPdf: (uri, name) async {
        expect(uri, 'content://audit/1');
        opens++;
        await pending.future;
      },
    )));
    await t.pumpWidget(phone(true));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await t.pumpWidget(phone(false));
    await t.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await t.enterText(find.byKey(const ValueKey('tour-phone-search')), 'underwriting');
    await t.pumpAndSettle();
    final row = find.byKey(const ValueKey('phone-pdf-content://audit/1'));
    expect(row.hitTestable(), findsOneWidget);
    for (var i = 0; i < 4; i++) {
      await t.tap(row);
      await t.pump(const Duration(milliseconds: 40));
    }
    final count = opens;
    pending.complete();
    await t.pumpAndSettle();
    expect(count, 1);
    await t.tap(row);
    await t.pumpAndSettle();
    expect(opens, 2);
  });

  testWidgets('ABC save category using keyboard persists after reopening', (t) async {
    const screen=MaterialApp(home: Scaffold(body:CategoriesScreen(categoriesOnly:true)));
    await t.pumpWidget(screen);
    await settleData(t);
    await press(t,find.text('Add'));
    await t.enterText(find.byType(TextField),'ABC policies');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settleData(t);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pumpWidget(screen);
    await settleData(t);
    expect(find.text('ABC policies'),findsOneWidget);
  });
  for(final route in [('Recover existing PDFs','Recover existing PDFs'),('Restore previous data','Restore DocsGrid data')]){
    testWidgets('ABC first launch opens ${route.$1}',(t) async {
      SharedPreferences.setMockInitialValues({});
      await t.pumpWidget(MaterialApp(home:DocsGridHome(darkMode:false,onDarkModeChanged:(_){})));
      await settleData(t);
      await press(t,find.text(route.$1));
      expect(find.widgetWithText(AppBar,route.$2),findsOneWidget);
      expect(find.text('Start fresh'),findsNothing);
      expect((await SharedPreferences.getInstance()).getBool('docsgrid_restore_prompt_shown'),true);
    });
  }

  testWidgets('Reminder blank save explains the error and cancel writes nothing', (t) async {
    await t.pumpWidget(const MaterialApp(home: RemindersScreen()));
    await settleData(t);
    await press(t, find.text('Add reminder'));
    await press(t, find.text('Save'));
    expect(find.text('Enter a reminder title.'), findsOneWidget);
    expect(find.text('New reminder'), findsOneWidget);
    await press(t, find.text('Cancel'));
    expect(find.text('New reminder'), findsNothing);
    expect(await t.runAsync(() => db.query('reminders')), isEmpty);
  });

  testWidgets('Overdue reminder remains editable and date picker can be cancelled', (t) async {
    await t.runAsync(() => db.insert('reminders', {
      'id': 'expired', 'title': 'Expired policy', 'remind_at_utc': '2020-01-01T12:00:00Z',
      'next_fire_at_utc': '2020-01-01T12:00:00Z', 'timezone_id': 'UTC',
      'enabled': 0, 'status': 'scheduled', 'created_at': stamp, 'updated_at': stamp,
    }));
    await t.pumpWidget(const MaterialApp(home: RemindersScreen()));
    await settleData(t);
    await press(t, find.byType(PopupMenuButton<String>));
    await press(t, find.text('Edit'));
    await press(t, find.text('Update'));
    expect(find.text('Choose a future date and time.'), findsOneWidget);
    await press(t, find.text('Date & time'));
    expect(find.byType(DatePickerDialog), findsOneWidget);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    await press(t, find.text('Cancel'));
    final rows = await t.runAsync(() => db.query('reminders'));
    expect(rows!.single['enabled'], 0);
    expect(rows.single['remind_at_utc'], '2020-01-01T12:00:00Z');
  });

  testWidgets('Tag creation persists across route recreation and dark text stays readable', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(480, 1100);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.view.resetPhysicalSize);
    Future<void> mount() async {
      await t.pumpWidget(MaterialApp(theme: ThemeData.dark(),
          home: const Scaffold(body: CategoriesScreen(tagsOnly: true))));
      await settleData(t);
    }
    await mount();
    await press(t, find.text('Add'));
    await t.enterText(find.byType(TextField), 'Audit renewal');
    await press(t, find.text('Save'));
    await t.pumpWidget(const SizedBox.shrink());
    await mount();
    expect(find.text('Audit renewal'), findsOneWidget);
    final disclosure = find.textContaining('Categories and tags are stored locally');
    final fg = t.widget<Text>(disclosure).style!.color!;
    final bg = Theme.of(t.element(disclosure)).scaffoldBackgroundColor;
    final ratio = (Color.alphaBlend(fg, bg).computeLuminance() + .05) /
        (bg.computeLuminance() + .05);
    expect(ratio, greaterThanOrEqualTo(4.5));
    await press(t, find.text('Audit renewal'));
    await t.enterText(find.byType(TextField), 'Discard this name');
    await press(t, find.text('Cancel'));
    expect(find.text('Audit renewal'), findsOneWidget);
    expect(find.text('Discard this name'), findsNothing);
  });

  testWidgets('About privacy round trip and unavailable version fallback', (t) async {
    await t.pumpWidget(const MaterialApp(home: AboutDocsGridScreen()));
    await settleData(t);
    expect(find.text('Version unavailable'), findsOneWidget);
    await press(t, find.text('Privacy Policy'));
    expect(find.text('About DocsGrid'), findsNothing);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('About DocsGrid'), findsOneWidget);
  });

  testWidgets('Settings can turn dark appearance on and off in one visit', (t) async {
    final changes = <bool>[];
    await t.pumpWidget(MaterialApp(home: DocsGridHome(
        darkMode: false, onDarkModeChanged: changes.add)));
    await settleData(t);
    await press(t, find.byTooltip('Settings'));
    final toggle = find.byKey(const ValueKey('tour-settings-dark'));
    for (final enabled in [true, false]) {
      await press(t, toggle);
      expect(t.widget<SwitchListTile>(toggle).value, enabled);
    }
    expect(changes, [true, false]);
    await press(t, find.text('Home Customisation'));
    expect(find.byType(HomeCustomisationScreen), findsOneWidget);
    await t.binding.handlePopRoute();
    await settleData(t);
    expect(t.widget<SwitchListTile>(toggle).value, isFalse);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 3));
  });

  testWidgets('Lock unavailable does not claim to enable protection', (t) async {
    await AppLockController.instance.load();
    await t.pumpWidget(const MaterialApp(home: AppLockScreen()));
    await press(t, find.text('Enable App Lock'));
    expect(find.textContaining('Unlock was not completed'), findsOneWidget);
    expect(t.widget<SwitchListTile>(find.byType(SwitchListTile)).value, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(AppLockController.enabledKey), isNot(true));
  });

  testWidgets('History cancellation preserves activity and clear keeps the PDF', (t) async {
    await t.runAsync(() async {
      await insertPdf('policy', 'Vehicle insurance renewal');
      await db.insert('history', {'id': 'view', 'document_id': 'policy',
        'action': 'opened', 'created_at': stamp});
    });
    await t.pumpWidget(const MaterialApp(home: HistoryScreen()));
    await settleData(t);
    await press(t, find.byTooltip('Clear history'));
    await press(t, find.text('Cancel'));
    expect(await t.runAsync(() => db.query('history')), hasLength(1));
    await press(t, find.byTooltip('Clear history'));
    await press(t, find.text('Clear history'));
    expect(await t.runAsync(() => db.query('history')), isEmpty);
    expect(await t.runAsync(() => db.query('documents')), hasLength(1));
  });



  testWidgets('ABC Apple Files folder cancellation leaves the Phone tab and records intact',(t) async {
    const native=MethodChannel('docsgrid/storage');
    var choices=0;
    messenger.setMockMethodCallHandler(native,(call) async {
      if(call.method=='choosePhoneFolder'){choices++;return null;}
      if(call.method=='consumeSharedPdfs')return <Object?>[];
      throw MissingPluginException(call.method);
    });
    addTearDown(()=>messenger.setMockMethodCallHandler(native,null));
    await t.pumpWidget(MaterialApp(home:DocsGridHome(darkMode:false,onDarkModeChanged:(_){},
      iosPhoneStorage:StorageLocationService.forTesting(TargetPlatform.iOS))));
    await settleData(t);
    await press(t,find.byKey(const ValueKey('tour-phone-tab')));
    await press(t,find.byTooltip('Choose Apple Files folder'));
    expect(choices,1);
    expect(t.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,0);
    expect(await t.runAsync(()=>db.query('documents')),isEmpty);
  });

  testWidgets('ABC notification permission, disabled settings and precision fallback',(t) async {
    const native=MethodChannel('docsgrid/notifications');
    var opens=0;
    messenger.setMockMethodCallHandler(native,(call) async {
      if(call.method=='openSettings'){opens++;return true;}
      throw MissingPluginException(call.method);
    });
    addTearDown(()=>messenger.setMockMethodCallHandler(native,null));
    await t.pumpWidget(const MaterialApp(home:RemindersScreen(platformForTesting:TargetPlatform.android)));
    await settleData(t);
    expect(find.text("Notifications are disabled"), findsOneWidget);
    await press(t,find.text('Allow notifications'));
    expect(find.textContaining("Could not request notification permission"), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await press(t,find.text('Open settings'));
    expect(opens,1);
    await press(t,find.text('Enable precise reminders'));
    expect(find.textContaining("Could not change reminder timing"), findsOneWidget);
    expect(find.text('Enable precise reminders'),findsOneWidget);
    expect(await t.runAsync(()=>db.query('reminders')),isEmpty);
  });

  testWidgets('ABC backup usage row recovers from inaccessible storage',(t) async {
    final probe=_ArchiveProbe();
    await t.pumpWidget(MaterialApp(home:Scaffold(body:DocumentToolsScreen(service:probe))));
    await settleData(t);
    probe.available=true;
    await press(t,find.textContaining('Backup storage unavailable'));
    expect(find.textContaining('0 ZIP files'),findsOneWidget);
    expect(find.textContaining('Backup storage unavailable'),findsNothing);
  });

  testWidgets('Backup cleanup and export explain an empty archive directory', (t) async {
    final probe = _ArchiveProbe();
    await t.pumpWidget(MaterialApp(home: Scaffold(body: DocumentToolsScreen(service: probe))));
    await settleData(t);
    expect(find.textContaining('Backup storage unavailable'), findsOneWidget);
    expect(find.textContaining('checking availability'), findsNothing);
    probe.available = true;
    await press(t, find.byTooltip('Retry backup storage'));
    expect(find.textContaining('Backup storage unavailable'), findsNothing);
    expect(find.textContaining('0 ZIP files'), findsOneWidget);
    await press(t, find.text('Clean'));
    expect(find.text('No manual backups to clean.'), findsOneWidget);
    // The indeterminate progress animation runs behind both dialogs until
    // the user dismisses them. Wait for the button, not for global idleness.
    Future<void> dismiss(String label) async {
      final button = find.text(label).hitTestable();
      expect(button, findsOneWidget);
      await t.tap(button);
      await settleData(t);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    }
    await dismiss('Close');
    await press(t, find.text('Export'));
    expect(find.text('No manual backups available.'), findsOneWidget);
    expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Continue')).onPressed, isNull);
    await dismiss('Cancel');
    expect(find.text('Full Backup'), findsOneWidget);
  });

  testWidgets('Pin, open and remove a shortcut without deleting the folder', (t) async {
    await t.runAsync(() => db.insert('folders', {
      'id': 'work', 'name': 'Work', 'sort_order': 0, 'created_at': stamp, 'updated_at': stamp,
    }));
    String? opened;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: QuickAccessCard(
        onOpen: (pin) async { opened = pin.id; }))));
    await settleData(t);
    await press(t, find.text('Add'));
    await press(t, find.text('Work'));
    await t.binding.handlePopRoute();
    await settleData(t);
    await press(t, find.text('Work'));
    expect(opened, 'work');
    await press(t, find.byTooltip('Quick Access options'));
    await press(t, find.text('Edit'));
    await press(t, find.byTooltip('Remove shortcut'));
    await press(t, find.text('Save order'));
    expect(find.text('Work'), findsNothing);
    expect(await t.runAsync(() => db.query('folders')), hasLength(1));
  });

  testWidgets('Smart collection cancellation leaves no saved rule', (t) async {
    await t.pumpWidget(const MaterialApp(home: SmartCollectionsScreen()));
    await settleData(t);
    await press(t, find.text('New collection'));
    expect(find.text('New Smart Collection'), findsOneWidget);
    await press(t, find.text('Cancel'));
    expect(await t.runAsync(() => db.query('smart_collections')), isEmpty);
  });

  testWidgets('Expiry filters and profile notes survive navigation', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(480, 1600);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.runAsync(() async {
      await insertPdf('policy', 'Renewal');
      await db.update('documents', {'expiry_date': '2025-01-10'});
    });
    await t.pumpWidget(MaterialApp(home: DocumentExpiryScreen(clock: () => DateTime(2026))));
    await settleData(t);
    await press(t, find.text('Active (0)'));
    expect(find.text('No documents in this group'), findsOneWidget);
    await press(t, find.text('Expired (1)'));
    await press(t, find.text('Renewal.pdf'));
    await press(t, find.text('Personal Notes'));
    await t.enterText(find.byType(TextField), 'Check policy number');
    await press(t, find.text('Save notes'));
    expect(find.text('Check policy number'), findsOneWidget);
    await t.binding.handlePopRoute();
    await settleData(t);
    await press(t, find.text('Renewal.pdf'));
    expect(find.text('Check policy number'), findsOneWidget);
  });

  for (final section in OrganizationSection.values) {
    testWidgets('Search, view and manage / ${section.name}', (t) async {
      OrganizationSection? managed;
      await t.pumpWidget(MaterialApp(home: OrganizationBrowserScreen(
        section: section, onManage: (value) async { managed = value; },
        onOpen: (_) async {}, onAction: (_, _) async {}, onBulkAction: (_, _) async {})));
      await settleData(t);
      final grid = find.byTooltip('Grid view');
      final toGrid = grid.evaluate().isNotEmpty;
      await press(t, toGrid ? grid : find.byTooltip('List view'));
      expect(find.byTooltip(toGrid ? 'List view' : 'Grid view'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'missing-group-938');
      await settleData(t);
      expect(find.text('No matching folders'), findsOneWidget);
      await press(t, find.byTooltip('Manage collections'));
      expect(managed, section);
    });
  }

  testWidgets('First launch on compact Home can postpone recovery without a reset', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(340, 740);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(1.25)), child: child!),
      home: DocsGridHome(darkMode: false, onDarkModeChanged: (_) {}),
    ));
    await settleData(t);
    await press(t, find.text('Later'));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('docsgrid_restore_prompt_shown'), isNot(true));
    expect(DateTime.parse(prefs.getString('docsgrid_restore_prompt_snoozed_until')!)
        .isAfter(DateTime.now()), isTrue);
    expect(find.byTooltip('Settings'), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 3));
  });
}
