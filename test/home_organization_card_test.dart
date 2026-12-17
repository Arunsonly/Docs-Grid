import 'dart:async';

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

class _DelayedProbeRepository extends _ProbeRepository {
  final pending = Completer<List<OrganizationPreview>>();

  @override
  Future<List<OrganizationPreview>> preview(
      OrganizationSection section, OrganizationGroup group) {
    if (section == OrganizationSection.categories) {
      previews.add(group.id);
      return pending.future;
    }
    return super.preview(section, group);
  }
}

void main() {
  const collapse = ValueKey('home-organize-collapse');


  testWidgets('ABC retry preview and switch category before opening the new PDF',(t) async {
    String? opened;
    final repo=_Retry();
    await t.pumpWidget(MaterialApp(home:Scaffold(body:HomeOrganizationCard(
      active:true,repository:repo,onOpen:(id) async {opened=id;},onManage:(_) async {}))));
    await t.tap(find.byKey(const ValueKey('home-organize-categories')));
    await t.pumpAndSettle();
    await t.tap(find.text('Could not load preview. Retry'));
    await t.pumpAndSettle();
    expect(find.text('Could not load preview. Retry'),findsNothing);
    await t.tap(find.text('Second'));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('home-organize-pdf-b')));
    await t.pumpAndSettle();
    expect(opened,'b');
  });

  testWidgets('all three sections can collapse and reopen without extra reads',
      (tester) async {
    final repository = _ProbeRepository();
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: HomeOrganizationCard(
        active: true, repository: repository,
        onOpen: (_) async {}, onManage: (_) async {},
      ),
    )));
    expect(find.byKey(collapse), findsNothing);
    expect(find.text('View all'), findsNothing);
    expect(repository.requested, isEmpty);
    for (final section in OrganizationSection.values) {
      final tile = find.byKey(ValueKey('home-organize-${section.name}'));
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byKey(collapse), findsOneWidget);
      expect(find.byIcon(Icons.keyboard_arrow_up), findsOneWidget);
      expect(find.text('View all'), findsOneWidget);
      expect(find.byType(ChoiceChip), findsOneWidget);
      expect(find.text('No matching Grid PDFs'), findsOneWidget);
      final count = repository.requested.length;
      final previewCount = repository.previews.length;
      await tester.tap(find.byKey(collapse));
      await tester.pumpAndSettle();
      expect(find.byKey(collapse), findsNothing);
      expect(find.text('View all'), findsNothing);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('No matching Grid PDFs'), findsNothing);
      for (final item in OrganizationSection.values) {
        expect(find.byKey(ValueKey('home-organize-${item.name}')), findsOneWidget);
      }
      expect(repository.requested.length, count);
      expect(repository.previews.length, previewCount);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(repository.requested.length, count + 1);
      expect(find.text('View all'), findsOneWidget);
      await tester.tap(find.byKey(collapse));
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('collapse during loading ignores the stale preview after reopen',
      (tester) async {
    final repository = _DelayedProbeRepository();
    await tester.pumpWidget(MaterialApp(home: Scaffold(
      body: HomeOrganizationCard(
        active: true, repository: repository,
        onOpen: (_) async {}, onManage: (_) async {},
      ),
    )));
    await tester.tap(find.byKey(const ValueKey('home-organize-categories')));
    await tester.pump();
    await tester.pump();
    expect(repository.previews, ['categories']);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tap(find.byKey(collapse));
    await tester.pumpAndSettle();
    expect(find.text('View all'), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.tap(find.byKey(const ValueKey('home-organize-tags')));
    await tester.pumpAndSettle();
    expect(repository.previews, ['categories', 'tags']);
    expect(find.text('tags'), findsOneWidget);
    repository.pending.completeError(StateError('stale preview'));
    await tester.pumpAndSettle();
    expect(find.text('tags'), findsOneWidget);
    expect(find.text('Could not load preview. Retry'), findsNothing);
    expect(find.text('No matching Grid PDFs'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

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

  testWidgets('View all browses; long press still manages', (tester) async {
    final repository = _ProbeRepository();
    final browsed = <OrganizationSection>[];
    final managed = <OrganizationSection>[];
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: HomeOrganizationCard(
      active:true, repository:repository, onOpen: (_) async {},
      onManage:(section) async {managed.add(section);},
      onViewAll:(section) async {browsed.add(section);},
    ))));
    await tester.tap(find.byKey(const ValueKey('home-organize-categories')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('View all'));
    await tester.pumpAndSettle();
    expect(browsed,[OrganizationSection.categories]);
    expect(managed,isEmpty);
    await tester.longPress(find.byKey(const ValueKey('home-organize-categories')));
    await tester.pumpAndSettle();
    expect(managed,[OrganizationSection.categories]);
  });
}

class _Retry extends _ProbeRepository {
  int calls=0;
  @override
  Future<List<OrganizationGroup>> groups(OrganizationSection s) async {
    if(calls++==0) throw StateError('offline');
    return [OrganizationGroup('a','First'),OrganizationGroup('b','Second')];
  }
  @override
  Future<List<OrganizationPreview>> preview(OrganizationSection s,OrganizationGroup g) async =>
    [OrganizationPreview(id:g.id,name:g.name,uri:'file:///missing.pdf',sizeBytes:4)];
}
