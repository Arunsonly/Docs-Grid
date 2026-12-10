import 'package:docs_grid/features/about/about_docsgrid_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Privacy Policy is readable offline from About DocsGrid', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AboutDocsGridScreen()));
    await tester.pumpAndSettle();
    final tile = find.text('Privacy Policy');
    await tester.ensureVisible(tile);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.text('Privacy Policy'), findsOneWidget);
    expect(find.byWidgetPredicate((widget) => widget is SelectableText &&
        (widget.data?.contains('Data retention and deletion') ?? false)), findsOneWidget);
  });
}
