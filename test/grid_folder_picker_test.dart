import 'package:docs_grid/features/folders/data/folder_repository.dart';
import 'package:docs_grid/features/folders/domain/folder.dart';
import 'package:docs_grid/features/folders/presentation/grid_folder_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

FolderOption option(String id, String name, String path, {String? parent}) =>
    FolderOption(folder: Folder(
      id: id, name: name, parentId: parent,
      createdAt: DateTime(2026), updatedAt: DateTime(2026),
    ), path: path);

List<FolderOption> options() => [
  option('insurance', 'Insurance', 'Insurance'),
  option('motor', 'Motor', 'Insurance / Motor', parent: 'insurance'),
  option('claims', 'Claims', 'Insurance / Motor / Claims', parent: 'motor'),
  option('other', 'Claims', 'Business / Claims', parent: 'business'),
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('folder search matches parent and descendants, not unrelated siblings', () {
    expect(filterGridFolderOptions(options(), ' MOTOR ').map((f) => f.folder.id),
        ['motor', 'claims']);
    expect(filterGridFolderOptions(options(), 'claims').map((f) => f.folder.id),
        ['claims', 'other']);
    expect(filterGridFolderOptions(options(), 'Insurance / Motor').length, 2);
    expect(filterGridFolderOptions(options(), 'missing'), isEmpty);
  });

  test('filename validates a safe nonempty stem and preserves one PDF extension', () {
    expect(pdfMoveNameStem(' Policy.PDF '), 'Policy');
    expect(pdfMoveNameStem('Policy 2026'), 'Policy 2026');
    expect(validatePdfMoveName('Renewal.pdf'), isNull);
    expect(validatePdfMoveName('.pdf'), isNotNull);
    expect(validatePdfMoveName('../Policy.pdf'), isNotNull);
    expect(validatePdfMoveName('A\\B'), isNotNull);
    expect(validatePdfMoveName(List.filled(121, 'a').join()), isNotNull);
  });

  testWidgets('single Phone move edits name and selects matching descendant ID',
      (tester) async {
    GridDestinationChoice? result;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => TextButton(
        onPressed: () async {
          result = await showGridDestinationDialog(
            context, repository: FolderRepository(), options: options(),
            title: 'Move PDF to Grid', actionLabel: 'Move',
            originalName: 'Burglary_Claim_Form.pdf',
          );
        },
        child: const Text('Open dialog'),
      ),
    ))));
    await tester.tap(find.text('Open dialog'));
    await tester.pumpAndSettle();
    expect(find.text('Burglary_Claim_Form'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), 'Claim revised.pdf');
    await tester.tap(find.text('Destination folder'));
    await tester.pumpAndSettle();
    final search = find.byWidgetPredicate((w) =>
        w is TextField && w.decoration?.labelText == 'Search folders');
    await tester.enterText(search, 'Motor');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('grid-destination-motor')), findsOneWidget);
    expect(find.byKey(const ValueKey('grid-destination-claims')), findsOneWidget);
    expect(find.byKey(const ValueKey('grid-destination-other')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('grid-destination-claims')));
    await tester.pumpAndSettle();
    expect(find.text('Insurance / Motor / Claims'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Move'));
    await tester.pumpAndSettle();
    expect(result?.folderId, 'claims');
    expect(result?.pdfName, 'Claim revised');
  });

  testWidgets('batch move preserves individual names and supports root and cancel',
      (tester) async {
    GridDestinationChoice? result;
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(
      builder: (context) => TextButton(
        onPressed: () async {
          result = await showGridDestinationDialog(
            context, repository: FolderRepository(), options: options(),
            title: 'Move 2 PDFs to Grid', actionLabel: 'Move',
          );
        }, child: const Text('Open dialog'),
      ),
    ))));
    await tester.tap(find.text('Open dialog'));
    await tester.pumpAndSettle();
    expect(find.byType(TextFormField), findsNothing);
    expect(find.text('Original PDF names will be kept.'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Move'));
    await tester.pumpAndSettle();
    expect(result?.folderId, '');
    expect(result?.pdfName, isNull);
    await tester.tap(find.text('Open dialog'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });
}
