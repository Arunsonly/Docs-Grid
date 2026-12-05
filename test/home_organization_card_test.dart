import 'package:docs_grid/features/documents/data/home_organization_repository.dart';
import 'package:docs_grid/features/documents/presentation/home_organization_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _ProbeRepository extends HomeOrganizationRepository {
  final requested = <OrganizationSection>[];
  final previews = <String>[];

  @override
  Future<List<OrganizationGroup>> groups(OrganizationSection section) async {
    requested.add(section);
    return [OrganizationGroup(section.name, section.name)];
  }

  @override
  Future<List<OrganizationPreview>> preview(
      OrganizationSection section, OrganizationGroup group) async {
    previews.add(group.id);
    return [];
  }
}

void main() {
  testWidgets('no startup queries; tap loads only the chosen section; hold manages',
      (tester) async {
    final repository = _ProbeRepository();
    final managed = <OrganizationSection>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: HomeOrganizationCard(
        active: true, repository: repository,
        onOpen: (_) async {},
        onManage: (section) async { managed.add(section); },
      ),
    )));
    expect(repository.requested, isEmpty);
    expect(repository.previews, isEmpty);
    expect(find.byKey(const ValueKey('home-organize-categories')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-organize-tags')), findsOneWidget);
    expect(find.byKey(const ValueKey('home-organize-collections')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('home-organize-tags')));
    await tester.pumpAndSettle();
    expect(repository.requested, [OrganizationSection.tags]);
    expect(repository.previews, ['tags']);
    expect(find.text('No matching Grid PDFs'), findsOneWidget);
    await tester.longPress(find.byKey(const ValueKey('home-organize-collections')));
    await tester.pumpAndSettle();
    expect(managed, [OrganizationSection.collections]);
    expect(repository.requested, [OrganizationSection.tags]);
    await tester.tap(find.text('View all'));
    await tester.pumpAndSettle();
    expect(managed, [OrganizationSection.collections, OrganizationSection.tags]);
    expect(tester.takeException(), isNull);
  });
}
