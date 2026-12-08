import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/documents/presentation/quick_access_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Pins extends QuickAccessRepository {
  _Pins(this.items);
  final List<QuickPin> items;
  @override
  Future<List<QuickPin>> list() async => items;
}

void main() {
  Future<void> showCard(WidgetTester tester, List<QuickPin> pins) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: QuickAccessCard(repository: _Pins(pins), onOpen: (_) async {}),
    )));
    await tester.pumpAndSettle();
  }

  testWidgets('Quick Access header uses overflow with Add and Edit; trailing Add stays',
      (tester) async {
    await showCard(tester, [const QuickPin(PinKind.folder, 'a', name: 'Insurance')]);
    expect(find.text('Insurance'), findsOneWidget);
    expect(find.text('Edit'), findsNothing);
    expect(find.text('Add'), findsOneWidget);
    await tester.tap(find.byTooltip('Quick Access options'));
    await tester.pumpAndSettle();
    final items = tester.widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>)).toList();
    expect(items.map((item) => item.value), ['add', 'edit']);
    expect(items.every((item) => item.enabled), isTrue);
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(find.text('Edit Quick Access'), findsOneWidget);
    expect(find.text('Insurance'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Add'), findsOneWidget);
    expect(find.text('Insurance'), findsOneWidget);
  });

  testWidgets('empty shortcuts still allow Add, with Edit disabled',
      (tester) async {
    await showCard(tester, []);
    expect(find.text('Add'), findsOneWidget);
    await tester.tap(find.byTooltip('Quick Access options'));
    await tester.pumpAndSettle();
    final items = tester.widgetList<PopupMenuItem<String>>(find.byType(PopupMenuItem<String>)).toList();
    expect(items.singleWhere((item) => item.value == 'add').enabled, isTrue);
    expect(items.singleWhere((item) => item.value == 'edit').enabled, isFalse);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Add'), findsOneWidget);
  });
}
