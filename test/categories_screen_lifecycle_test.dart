import 'package:docs_grid/features/categories/data/category_repository.dart';
import 'package:docs_grid/features/categories/presentation/categories_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Categories extends CategoryRepository {
  final items = <CategoryRecord>[
    const CategoryRecord(id: 'builtin', name: 'Insurance', isBuiltIn: true),
    const CategoryRecord(id: 'custom', name: 'Clients', isBuiltIn: false),
  ];
  @override
  Future<List<CategoryRecord>> listCategories() async => List.of(items);
  @override
  Future<List<TagRecord>> listTags() async => [];
  @override
  Future<CategoryRecord> createCategory(String name) async {
    final item = CategoryRecord(id: 'new', name: name.trim(), isBuiltIn: false);
    items.add(item);
    return item;
  }
  @override
  Future<void> renameCategory(CategoryRecord item, String name) async {
    items[items.indexWhere((row) => row.id == item.id)] =
        CategoryRecord(id: item.id, name: name.trim(), isBuiltIn: false);
  }
  @override
  Future<void> deleteCategory(CategoryRecord item) async {
    items.removeWhere((row) => row.id == item.id);
  }
}

void main() {
  testWidgets('category screen preserves built-ins and supports custom category lifecycle', (tester) async {
    final repo = _Categories();
    await tester.pumpWidget(MaterialApp(home: Scaffold(body:
        CategoriesScreen(categoriesOnly: true, repository: repo))));
    await tester.pumpAndSettle();
    expect(find.text('Insurance'), findsOneWidget);
    expect(find.byIcon(Icons.lock_outline), findsOneWidget);
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Invoices');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Invoices'), findsOneWidget);
    final tile = find.ancestor(of: find.text('Invoices'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: tile, matching: find.byType(PopupMenuButton<String>)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Bills');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Bills'), findsOneWidget);
    final renamed = find.ancestor(of: find.text('Bills'), matching: find.byType(ListTile));
    await tester.tap(find.descendant(of: renamed, matching: find.byType(PopupMenuButton<String>)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Bills'), findsOneWidget);
    expect(repo.items.map((row) => row.name), containsAll(['Insurance', 'Clients', 'Bills']));
  });
}
