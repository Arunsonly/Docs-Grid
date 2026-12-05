import 'dart:io';

import 'package:docs_grid/features/documents/presentation/recent_horizontal_preview.dart';
import 'package:docs_grid/features/documents/presentation/document_thumbnail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('recent strip is horizontal and lazy, preserves open, hold and menu',
      (tester) async {
    final built = <int>{};
    final opened = <int>[];
    final held = <int>[];
    final actions = <int>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: 350, child: RecentHorizontalPreview(
        itemCount: 100, emptyLabel: 'No recent PDFs',
        itemBuilder: (context, index) {
          built.add(index);
          return RecentPreviewCard(
            thumbnail: const ColoredBox(color: Colors.white),
            name: 'Policy with a long name $index.pdf',
            activity: 'Yesterday, 12:12 · Open requested',
            onOpen: () => opened.add(index),
            onHold: () => held.add(index),
            actions: PopupMenuButton<String>(
              tooltip: 'Actions $index',
              onSelected: (_) => actions.add(index),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'details', child: Text('Details')),
              ],
            ),
          );
        },
      )),
    ))));
    await tester.pumpAndSettle();
    final strip = find.byKey(const ValueKey('recent-horizontal-strip'));
    expect(tester.widget<ListView>(strip).scrollDirection, Axis.horizontal);
    expect(built.length, lessThan(6));
    final name = find.text('Policy with a long name 0.pdf');
    expect(tester.widget<Text>(name).maxLines, 2);
    await tester.tap(name);
    await tester.pumpAndSettle();
    expect(opened,[0]);
    await tester.longPress(name);
    await tester.pumpAndSettle();
    expect(held,[0]);
    await tester.tap(find.byTooltip('Actions 0'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(actions,[0]);
    expect(opened,[0]);
    await tester.drag(strip, const Offset(-275,0));
    await tester.pumpAndSettle();
    expect(built.any((index) => index >= 3), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('large preview dimensions preserve thumbnail state and default sizing',
      (tester) async {
    const key = ValueKey('preview');
    Future<void> show(double w, double h) => tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Center(child: DocumentThumbnail(
        key: key, documentId: 'pdf', storagePath: '', sizeBytes: 0,
        width: w, height: h,
      ))),
    ));
    await show(48,64);
    final state = tester.state(find.byKey(key));
    expect(tester.getSize(find.byKey(key)), const Size(48,64));
    await show(118,118);
    expect(tester.state(find.byKey(key)), same(state));
    expect(tester.getSize(find.byKey(key)), const Size(118,118));
    await tester.pumpWidget(const SizedBox());
  });

  test('Home view toggle uses the recent strip and source badges are removed', () {
    final source = File('lib/features/documents/presentation/documents_screen.dart')
        .readAsStringSync();
    expect(source, contains('if (_gridView)\n                      _recentHorizontalPanel()'));
    expect(source, contains('onPressed: _toggleDocumentView'));
    expect(source, contains('docsgrid_document_grid_view_v1'));
    expect(source, isNot(contains('_recentSourceTag(')));
    expect(source, contains('_phoneRecentTile(items[index], horizontal: true)'));
    expect(source, contains('_recentDocumentTile(items[index], horizontal: true)'));
  });
}
