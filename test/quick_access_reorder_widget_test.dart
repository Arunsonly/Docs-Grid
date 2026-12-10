import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/documents/presentation/quick_access_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _PinsRepository extends QuickAccessRepository {
  @override
  Future<List<QuickPin>> list() async => const [
    QuickPin(PinKind.folder, 'a', name: 'Alpha'),
    QuickPin(PinKind.category, 'b', name: 'Beta'),
    QuickPin(PinKind.tag, 'c', name: 'Gamma'),
    QuickPin(PinKind.collection, 'd', name: 'Delta'),
  ];
}

void main() {
  testWidgets('Quick Access editor uses final reorder indices in both directions',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: QuickAccessCard(
        repository: _PinsRepository(),
        onOpen: (_) async {},
      )),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('quick-access-options')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();

    final list = find.byType(ReorderableListView);
    expect(list, findsOneWidget);
    const keys = ['folder:a', 'category:b', 'tag:c', 'collection:d'];

    List<String> displayedOrder() {
      final sorted = [...keys];
      sorted.sort((a, b) => tester.getTopLeft(find.byKey(ValueKey(a))).dy
          .compareTo(tester.getTopLeft(find.byKey(ValueKey(b))).dy));
      return sorted;
    }

    Future<void> move(int from, int to) async {
      // The new Flutter callback receives the final, already adjusted index.
      tester.widget<ReorderableListView>(list).onReorderItem!(from, to);
      await tester.pumpAndSettle();
      for (final key in keys) {
        expect(find.byKey(ValueKey(key)), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }

    expect(displayedOrder(), keys);
    await move(0, 3);
    expect(displayedOrder(), ['category:b', 'tag:c', 'collection:d', 'folder:a']);
    await move(3, 0);
    expect(displayedOrder(), keys);
    await move(1, 2);
    expect(displayedOrder(), ['folder:a', 'tag:c', 'category:b', 'collection:d']);
    await move(2, 1);
    expect(displayedOrder(), keys);
    await move(1, 1);
    expect(displayedOrder(), keys);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
