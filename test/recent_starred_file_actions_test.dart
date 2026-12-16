import 'package:docs_grid/features/documents/presentation/documents_screen.dart';
import 'package:docs_grid/features/documents/presentation/phone_storage_browser_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final items = <Map<String, Object?>>[
    {'uri': 'content://a', 'name': 'Alpha.pdf', 'folderPath': 'Internal/Policies'},
    {'uri': 'content://b', 'name': 'Beta.pdf', 'folderPath': 'Internal/Policies'},
  ];

  testWidgets('Recent/Starred selection moves all chosen PDFs in one call and retains selection on cancel', (tester) async {
    var calls = 0;
    List<Map<String, Object?>>? moved;
    await tester.pumpWidget(MaterialApp(home: PhoneRecentSelectionScreen(
      items: items, initialUri: 'content://a', starred: true,
      onOpen: (_) async {}, onShare: (_) async {}, onDelete: (_) async => false,
      onMove: (selected) async { calls++; moved = selected; return false; },
      onDetails: (_) async {}, onLocation: (_) async {},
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

  testWidgets('More shows Details and File Location and asks which selected PDF', (tester) async {
    String? located;
    String? details;
    await tester.pumpWidget(MaterialApp(home: PhoneRecentSelectionScreen(
      items: items, initialUri: 'content://a', starred: false,
      onOpen: (_) async {}, onShare: (_) async {}, onDelete: (_) async => false,
      onMove: (_) async => false,
      onDetails: (item) async { details = item['uri'] as String; },
      onLocation: (item) async { located = item['uri'] as String; },
    )));
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    expect(find.text('Details'), findsOneWidget);
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(details, 'content://a');
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('File Location'));
    await tester.pumpAndSettle();
    expect(find.text('Choose PDF'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(SimpleDialog), matching: find.text('Beta.pdf')));
    await tester.pumpAndSettle();
    expect(located, 'content://b');
  });

  testWidgets('Located Phone PDF is highlighted before first-page limit', (tester) async {
    final entries = <Map<String, Object?>>[
      for (var i = 0; i < 90; i++)
        {'name': 'A${i.toString().padLeft(3, '0')}.pdf', 'uri': 'content://${i}', 'folderPath': 'Internal/Policies'},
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
