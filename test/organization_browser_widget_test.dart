import 'package:docs_grid/features/documents/data/home_organization_repository.dart';
import 'package:docs_grid/features/documents/presentation/organization_browser_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Organization extends HomeOrganizationRepository {
  bool fail = false;
  final requests = <String>[];
  @override
  Future<List<OrganizationGroup>> groups(OrganizationSection section) async {
    if (fail) throw StateError('fixture failure');
    return const [
      OrganizationGroup('', 'All'),
      OrganizationGroup('insurance', 'Insurance', count: 0),
      OrganizationGroup('finance', 'Finance', count: 0),
    ];
  }

  @override
  Future<List<OrganizationPreview>> page(OrganizationSection section,
      OrganizationGroup group, {OrganizationPreview? after, String search = '',
      int limit = 60}) async {
    requests.add('${group.id}:$search:$limit');
    return [];
  }
}

void main() {
  testWidgets('organization search, view switch, navigation, retry and management use real screen',
      (tester) async {
    final repo = _Organization()..fail = true;
    final managed = <OrganizationSection>[];
    await tester.pumpWidget(MaterialApp(home: OrganizationBrowserScreen(
      section: OrganizationSection.categories, repository: repo,
      onManage: (section) async { managed.add(section); },
      onOpen: (_) async {}, onAction: (_, _) async {}, onBulkAction: (_, _) async {},
    )));
    await tester.pumpAndSettle();
    expect(find.text('Could not load folders. Retry'), findsOneWidget);
    repo.fail = false;
    await tester.tap(find.text('Could not load folders. Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Insurance'), findsOneWidget);
    expect(find.text('Finance'), findsOneWidget);
    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Grid view'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'unknown');
    await tester.pumpAndSettle();
    expect(find.text('No matching folders'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'insurance');
    await tester.pumpAndSettle();
    expect(find.text('Finance'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('organization-folder-insurance')));
    await tester.pumpAndSettle();
    expect(find.text('No matching Grid PDFs'), findsOneWidget);
    expect(repo.requests, contains('insurance::61'));
    await tester.enterText(find.byType(TextField), 'policy');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(repo.requests, contains('insurance:policy:61'));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Manage collections'));
    await tester.pumpAndSettle();
    expect(managed, [OrganizationSection.categories]);
  });
}
