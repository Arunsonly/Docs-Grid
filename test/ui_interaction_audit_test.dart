import 'dart:async';
import 'dart:math';

import 'package:docs_grid/features/documents/presentation/documents_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const files = [
  {'uri': 'content://one', 'name': 'One.pdf'},
  {'uri': 'content://two', 'name': 'Two.pdf'},
];

Future<void> launch(WidgetTester t, List<String> events, {
  bool starred = false,
  Future<bool> Function()? move,
  bool failDetails = false,
  double scale = 1,
}) async {
  await t.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
      child: child!,
    ),
    home: Builder(builder: (context) => Scaffold(body: TextButton(
      onPressed: () => Navigator.push<void>(context, MaterialPageRoute<void>(
        builder: (_) => PhoneRecentSelectionScreen(
          items: files, initialUri: 'content://one', starred: starred,
          onOpen: (row) async { events.add('open ${row["uri"]}'); },
          onMove: (rows) async {
            events.add('move ${rows.length}');
            return move == null ? false : await move();
          },
          onDelete: (rows) async { events.add('delete ${rows.length}'); return false; },
          onShare: (rows) async { events.add('share ${rows.length}'); },
          onRename: (row) async { events.add('rename ${row["uri"]}'); return false; },
          onDetails: (row) async {
            if (failDetails) throw StateError('provider offline');
            events.add('details ${row["uri"]}');
          },
          onLocation: (row) async { events.add('locate ${row["uri"]}'); },
        ),
      )),
      child: const Text('Launch'),
    ))),
  ));
  await tap(t, 'Launch');
}

Future<void> tap(WidgetTester t, String text) async {
  final target = find.text(text);
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget, reason: text);
  await t.tap(target);
  await t.pumpAndSettle();
  expect(t.takeException(), isNull);
}

void main() {
  for (final starred in [false, true]) {

    testWidgets('ABC share two items once from starred=$starred',(t) async {
      final events=<String>[];
      await launch(t,events,starred:starred);
      await tap(t,'Select all');
      expect(find.text('2 selected'),findsOneWidget);
      await tap(t,'Share');
      expect(events,['share 2']);
      expect(find.text('Launch'),findsOneWidget);
    });
    testWidgets('Action round trip starred=$starred', (t) async {
      final events = <String>[];
      await launch(t, events, starred: starred);
      await t.tap(find.byTooltip('Open PDF').first);
      await t.pumpAndSettle();
      for (final name in ['Rename', 'Details', 'File Location']) {
        await tap(t, 'More');
        await tap(t, name);
        expect(find.text('1 selected'), findsOneWidget);
      }
      await tap(t, 'Select all');
      await tap(t, 'Delete');
      await tap(t, 'Move');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.text(starred ? 'Starred' : 'Recent'), findsOneWidget);
      await tap(t, 'Two.pdf');
      await t.longPress(find.text('Two.pdf'));
      await t.pumpAndSettle();
      await tap(t, 'Share');
      expect(find.text('Launch'), findsOneWidget);
      expect(events, ['open content://one', 'rename content://one',
        'details content://one', 'locate content://one', 'delete 2', 'move 2',
        'open content://two', 'share 1']);
    });
  }

  testWidgets('Move in progress freezes selection and prevents duplicate requests', (t) async {
    final gate = Completer<bool>();
    final events = <String>[];
    await launch(t, events, move: () => gate.future);
    await t.tap(find.text('Move'));
    await t.pump();
    await t.tap(find.text('Move'));
    await t.tap(find.text('Select all'));
    await t.binding.handlePopRoute();
    await t.pump();
    expect(find.text('1 selected'), findsOneWidget);
    expect(t.widgetList<Checkbox>(find.byType(Checkbox)).every((w) => w.onChanged == null), isTrue);
    expect(events, ['move 1']);
    gate.complete(false);
    await t.pumpAndSettle();
    await tap(t, 'Select all');
    expect(find.text('2 selected'), findsOneWidget);
  });

  testWidgets('Provider failure is visible and next action remains available', (t) async {
    final events = <String>[];
    await launch(t, events, failDetails: true);
    await tap(t, 'More');
    await tap(t, 'Details');
    expect(find.textContaining('provider offline'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    await tap(t, 'Move');
    expect(events, ['move 1']);
  });

  testWidgets('Landscape large type keeps the final menu item reachable', (t) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(640, 280);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final events = <String>[];
    await launch(t, events, scale: 1.6);
    await tap(t, 'More');
    await tap(t, 'File Location');
    expect(events, ['locate content://one']);
  });

  testWidgets('Toolbar visual layout, minimum target size and labels survive resize', (t) async {
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await launch(t, []);
    for (final width in [320.0, 412.0, 760.0]) {
      t.view.physicalSize = Size(width, 700);
      await t.pumpAndSettle();
      for (final (i, name) in ['Move', 'Delete', 'Share', 'More'].indexed) {
        final button = find.widgetWithText(TextButton, name);
        final bounds = t.getRect(button);
        expect(bounds.height, greaterThanOrEqualTo(48));
        expect(bounds.width, greaterThanOrEqualTo(48));
        expect(bounds.center.dx, closeTo(6 + (width - 12) * (i + .5) / 4, 1));
        expect(bounds.bottom, lessThanOrEqualTo(700));
        expect(t.getSemantics(button).label, contains(name));
        expect(button.hitTestable(), findsOneWidget);
      }
    }
  });

  for (final seed in [17, 73, 2142]) {
    testWidgets('Seeded selection exploration $seed', (t) async {
      final rng = Random(seed);
      final events = <String>[];
      await launch(t, events);
      final selected = {0};
      for (var step = 0; step < 45; step++) {
        final index = rng.nextInt(2);
        final row = find.text(index == 0 ? 'One.pdf' : 'Two.pdf');
        if (selected.isEmpty) {
          await t.longPress(row);
          selected.add(index);
        } else {
          switch (rng.nextInt(5)) {
            case 0:
              await t.tap(find.text('Select all'));
              if (selected.length == 2) {
                selected.clear();
              } else {
                selected.addAll([0, 1]);
              }
            case 1:
              await t.binding.handlePopRoute();
              selected.clear();
            case 2:
              await t.tap(find.byType(Checkbox).at(index));
              if (!selected.remove(index)) selected.add(index);
            default:
              await t.tap(row);
              if (!selected.remove(index)) selected.add(index);
          }
        }
        await t.pumpAndSettle();
        expect(t.takeException(), isNull, reason: 'seed $seed step $step');
        expect(find.text(selected.isEmpty ? 'Recent' : '${selected.length} selected'),
            findsOneWidget, reason: 'seed $seed step $step');
        if (selected.isNotEmpty) {
          expect(t.widgetList<Checkbox>(find.byType(Checkbox)).map((w) => w.value),
              [selected.contains(0), selected.contains(1)]);
        }
      }
      expect(events, isEmpty);
    });
  }
}
