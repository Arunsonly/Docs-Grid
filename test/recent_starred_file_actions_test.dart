import 'package:docs_grid/features/documents/presentation/home_customisation_screen.dart';
import 'package:docs_grid/features/documents/presentation/documents_screen.dart';
import 'package:docs_grid/features/documents/presentation/phone_storage_browser_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final items = <Map<String, Object?>>[
    {'uri': 'content://a', 'name': 'Alpha.pdf', 'folderPath': 'Internal/Policies', 'sizeBytes': 1048576},
    {'uri': 'content://b', 'name': 'Beta.pdf', 'folderPath': 'Internal/Policies', 'sizeBytes': 2097152},
  ];

  testWidgets('Recent/Starred selection moves all chosen PDFs in one call and retains selection on cancel', (tester) async {
    var calls = 0;
    List<Map<String, Object?>>? moved;
    await tester.pumpWidget(MaterialApp(home: PhoneRecentSelectionScreen(
      items: items, initialUri: 'content://a', starred: true,
      onOpen: (_) async {}, onShare: (_) async {}, onDelete: (_) async => false,
      onMove: (selected) async { calls++; moved = selected; return false; },
      onDetails: (_) async {}, onLocation: (_) async {}, onRename: (_) async => false,
    )));
    expect(find.text('Copy'), findsNothing);
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.text('Move'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(moved!.map((item) => item['uri']), ['content://a', 'content://b']);
    expect(find.text('2 selected'), findsOneWidget);
  });

  testWidgets('Single More supports rename, details and location; multiple More only summarizes', (tester) async {
    String? located;
    String? details;
    String? renamed;
    await tester.pumpWidget(MaterialApp(home: PhoneRecentSelectionScreen(
      items: items, initialUri: 'content://a', starred: false,
      onOpen: (_) async {}, onShare: (_) async {}, onDelete: (_) async => false,
      onMove: (_) async => false,
      onDetails: (item) async { details = item['uri'] as String; },
      onLocation: (item) async { located = item['uri'] as String; },
      onRename: (item) async { renamed = item['uri'] as String; return false; },
    )));
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsOneWidget);
    expect(find.text('File Location'), findsOneWidget);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(details, 'content://a');
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    expect(renamed, 'content://a');
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('File Location'));
    await tester.pumpAndSettle();
    expect(located, 'content://a');
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.text('Rename'), findsNothing);
    expect(find.text('File Location'), findsNothing);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('2 items'), findsOneWidget);
    expect(find.text('2 files'), findsOneWidget);
    expect(find.text('3.00 MB (3145728 bytes)'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
  });

  testWidgets('Home customisation shows and persists separate activity switches', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: HomeCustomisationScreen()));
    await tester.pumpAndSettle();
    final recent = find.byKey(const ValueKey('tour-custom-recent'));
    final starred = find.byKey(const ValueKey('tour-custom-starred'));
    await tester.ensureVisible(recent);
    expect(tester.widget<SwitchListTile>(recent).value, isTrue);
    await tester.tap(recent);
    await tester.pumpAndSettle();
    await tester.ensureVisible(starred);
    expect(tester.widget<SwitchListTile>(starred).value, isTrue);
    await tester.tap(starred);
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(HomeSections.prefix + 'recent'), isFalse);
    expect(prefs.getBool(HomeSections.prefix + 'starred'), isFalse);
    await HomeSections.load();
    expect(HomeSections.enabled.value.contains('recent'), isFalse);
    expect(HomeSections.enabled.value.contains('starred'), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await HomeSections.setVisible('recent', true);
    await HomeSections.setVisible('starred', true);
  });

  testWidgets('Located Phone PDF is highlighted before first-page limit', (tester) async {
    final entries = <Map<String, Object?>>[
      for (var i = 0; i < 90; i++)
        {'name': 'A${i.toString().padLeft(3, '0')}.pdf', 'uri': 'content://$i', 'folderPath': 'Internal/Policies'},
      {'name': 'Zulu.pdf', 'uri': 'content://target', 'folderPath': 'Internal/Policies'},
      {'name': 'Zulu.pdf', 'uri': 'content://other', 'folderPath': 'Internal/Other'},
    ];
    await tester.pumpWidget(MaterialApp(home: PhoneStorageBrowserScreen(
      rootName: 'Internal Storage', entries: entries, initialPath: 'Internal/Policies',
      initialPdfUri: 'content://target', onOpenPdf: (_, _) async {},
    )));
    await tester.pumpAndSettle();
    final target = find.byKey(const ValueKey('phone-pdf-content://target'));
    expect(target, findsOneWidget);
    expect(tester.widget<ListTile>(target).tileColor, isNotNull);
    expect(find.byKey(const ValueKey('phone-pdf-content://other')), findsNothing);
    expect(tester.getTopLeft(target).dy, lessThan(tester.getTopLeft(find.byKey(const ValueKey('phone-pdf-content://0'))).dy));
  });
}
