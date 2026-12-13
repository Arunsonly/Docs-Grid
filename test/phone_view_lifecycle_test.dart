import 'dart:async';
import 'dart:collection';

import 'package:docs_grid/features/documents/data/phone_media_row.dart';
import 'package:docs_grid/features/documents/data/phone_resource_policy.dart';
import 'package:docs_grid/features/documents/data/phone_shared_inventory.dart';
import 'package:docs_grid/features/documents/presentation/phone_storage_browser_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _Row = Map<String, Object?>;

class _Policy extends PhoneResourcePolicy {
  bool get observed => hasListeners;
}

_Row _pdf(int id, String name, [String folder = 'Download']) => {
  'name': '$name.pdf',
  'uri': 'content://media/external_primary/file/$id',
  'folderPath': 'Internal/$folder',
  'isDirectory': false,
  'sizeBytes': 120,
};

// Count reads, not wall-clock thresholds on shared CI machines. Searching
// cached rows must not walk the master list to recreate the same view.
class _Inventory extends ListBase<_Row> {
  _Inventory(this.rows);
  final List<_Row> rows;
  int reads = 0;

  @override
  int get length => rows.length;
  @override
  set length(int value) => throw UnsupportedError('immutable');
  @override
  _Row operator [](int index) {
    reads++;
    return rows[index];
  }

  @override
  void operator []=(int index, _Row value) =>
      throw UnsupportedError('immutable');
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> showBrowser(
    WidgetTester tester,
    List<_Row> entries, {
    required PhoneResourcePolicy policy,
    bool active = true,
    bool complete = true,
    String scope = '',
    Future<bool> Function(List<_Row>)? move,
    Future<void> Function()? refresh,
    String initialPath = '',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PhoneStorageBrowserScreen(
            key: const ValueKey('phone-lifetime'),
            embedded: true,
            rootName: 'Internal Storage',
            active: active,
            inventoryComplete: complete,
            initialPath: initialPath,
            entries: entries,
            cacheScope: scope,
            resources: policy,
            onOpenPdf: (_, _) async {},
            onMoveSelectedWithinPhone: move,
            onRefresh: refresh,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    '10k replacement, queries and visibility reuse only current groups',
    (tester) async {
      final policy = _Policy();
      final inventory = PhoneSharedInventory.forStorage(Object());
      _Row media(int id, String name) => {
        ..._pdf(id, name),
        'volumeName': 'external_primary',
        'lastModified': 1794904000000,
        'sizeKnown': true,
        'generationModified': id,
      };
      final old = _Inventory(
        inventory.publish(
          'scope',
          List.generate(
            10000,
            (i) => media(i, i == 9999 ? 'Needle-old' : 'File-$i'),
          ),
        ),
      );
      expect(old.rows.last, isA<PhoneMediaRow>());
      await showBrowser(tester, old, policy: policy);
      expect(policy.observed, isTrue);
      await tester.enterText(find.byType(TextField), 'Needle');
      await tester.pump();
      expect(find.text('Needle-old.pdf'), findsOneWidget);
      final before = old.reads;
      final current = _Inventory(
        inventory.publish('scope', [
          ...old.rows.take(9999),
          media(9999, 'Needle-new'),
        ]),
      );
      expect(current.rows.first, same(old.rows.first));
      await showBrowser(tester, current, policy: policy);
      expect(find.text('Needle-new.pdf'), findsOneWidget);
      expect(find.text('Needle-old.pdf'), findsNothing);
      // Filtering and grouping each traverse the source once. There must be
      // no third traversal to build a URI set for an empty selection.
      expect(current.reads, 20000);
      final reads = current.reads;
      for (var i = 0; i < 3; i++) {
        policy.didChangeAppLifecycleState(AppLifecycleState.paused);
        await showBrowser(tester, current, policy: policy, active: false);
        policy.didHaveMemoryPressure();
        policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
        await showBrowser(tester, current, policy: policy);
        await tester.enterText(find.byType(TextField), 'Needle-absent');
        await tester.pump();
        expect(find.text('Needle-new.pdf'), findsNothing);
        await tester.enterText(find.byType(TextField), 'Needle-new');
        await tester.pump();
        expect(find.text('Needle-new.pdf'), findsOneWidget);
      }
      expect(current.reads, reads);
      expect(old.reads, before);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(policy.observed, isFalse);
      policy.dispose();
    },
  );

  testWidgets(
    'an updated folder keeps its scroll position and visible row identity',
    (tester) async {
      final policy = PhoneResourcePolicy();
      final rows = List.generate(
        180,
        (i) => _pdf(i, 'Page-${i.toString().padLeft(3, '0')}'),
      );
      await showBrowser(
        tester,
        rows,
        policy: policy,
        initialPath: 'Internal/Download',
      );
      await tester.drag(find.byType(ListView), const Offset(0, -350));
      await tester.pumpAndSettle();
      final scrollable = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      final state = tester.state<ScrollableState>(scrollable);
      final offset = state.position.pixels;
      expect(offset, greaterThan(0));
      policy.didHaveMemoryPressure();
      await showBrowser(
        tester,
        [...rows, _pdf(181, 'Z-new')],
        policy: policy,
        initialPath: 'Internal/Download',
      );
      expect(tester.state<ScrollableState>(scrollable), same(state));
      expect(state.position.pixels, offset);
      expect(find.text('181 PDFs'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      policy.dispose();
    },
  );

  testWidgets('partial inventory cannot prune selection or move a subset',
      (tester) async {
    final policy = PhoneResourcePolicy()..didHaveMemoryPressure();
    var moves = 0;
    Future<void> render(List<_Row> rows, bool complete) => showBrowser(
      tester,
      rows,
      policy: policy,
      complete: complete,
      scope: 'stable',
      initialPath: 'Internal/Download',
      move: (items) async {
        moves++;
        return false;
      },
    );
    final partial = [_pdf(1, 'One')];
    await render([...partial, _pdf(2, 'Two')], true);
    await tester.longPress(find.text('Two.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('One.pdf'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await render(partial, false);
    expect(find.text('2 selected'), findsOneWidget);
    final move = find.byKey(const ValueKey('phone-pdf-move-selected'));
    await tester.tap(move);
    await tester.pumpAndSettle();
    expect(moves, 0);
    expect(find.textContaining('Some selected PDFs'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    // Verification can publish the same shared list instance.
    await render(partial, true);
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(move);
    await tester.pumpAndSettle();
    expect(moves, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    policy.dispose();
  });

  testWidgets('pending move keeps chosen row but cannot refresh a new grant', (
    tester,
  ) async {
    final policy = PhoneResourcePolicy()..didHaveMemoryPressure();
    final done = Completer<bool>();
    final old = _pdf(1, 'Original');
    List<_Row>? chosen;
    var refreshed = 0;
    Future<void> render(List<_Row> rows, String scope) => showBrowser(
      tester,
      rows,
      policy: policy,
      scope: scope,
      initialPath: 'Internal/Download',
      move: (items) {
        chosen = items;
        return done.future;
      },
      refresh: () async {
        refreshed++;
      },
    );
    await render([old], 'grant-a');
    await tester.longPress(find.text('Original.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('phone-pdf-move-selected')));
    await tester.pump();
    expect(chosen!.single, same(old));
    policy.didChangeAppLifecycleState(AppLifecycleState.hidden);
    policy.didHaveMemoryPressure();
    await render([_pdf(1, 'Renamed'), _pdf(2, 'Created')], 'grant-a');
    expect(find.text('Renamed.pdf'), findsOneWidget);
    expect(find.text('1 selected'), findsOneWidget);
    await render([_pdf(1, 'Renamed', 'Moved'), _pdf(2, 'Created')], 'grant-a');
    expect(find.text('Renamed.pdf'), findsNothing);
    expect(find.text('Created.pdf'), findsOneWidget);
    await render([_pdf(1, 'Renamed', 'Moved')], 'grant-a');
    expect(find.text('Created.pdf'), findsNothing);
    expect(find.byTooltip('Back to folders'), findsOneWidget);
    await render([_pdf(1, 'Different')], 'grant-b');
    // A re-grant of the original roots is still a new authorization epoch.
    await render([_pdf(1, 'Regranted')], 'grant-a');
    policy.didChangeAppLifecycleState(AppLifecycleState.resumed);
    done.complete(true);
    await tester.pumpAndSettle();
    expect(chosen!.single['name'], 'Original.pdf');
    expect(refreshed, 0);
    expect(find.text('Regranted.pdf'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('phone-pdf-floating-selection-bar')),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    policy.dispose();
  });
}
