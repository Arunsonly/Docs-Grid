import 'package:docs_grid/features/about/about_docsgrid_screen.dart';
import 'package:docs_grid/features/about/app_tour.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('docsgrid/about');

  testWidgets('ABC close tour releases the target', (tester) async {
    var taps = 0;
    TourAction? result;
    const targetKey = ValueKey<String>('actual-control');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      return Column(children: [
        TextButton(key: targetKey, onPressed: () => taps++, child: const Text('Existing action')),
        TextButton(onPressed: () async {
          final rect = await AppTour.locate(context, 'actual-control');
          if (!context.mounted || rect == null) return;
          result = await AppTour.present(context, rect,
            const TourStep('home', 'actual-control', 'Real control', 'Read-only guidance'),
            first: true, last: false, position: 1, total: 2);
        }, child: const Text('Start guide')),
      ]);
    }))));
    await tester.tap(find.text('Start guide'));
    await tester.pumpAndSettle();
    expect(find.text('Real control'), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.byKey(targetKey, skipOffstage: false)));
    await tester.pumpAndSettle();
    expect(taps, 0);
    await tester.tap(find.byTooltip('Close tour'));
    await tester.pumpAndSettle();
    expect(result, TourAction.skip);
    await tester.tap(find.byKey(targetKey));
    expect(taps, 1);
  });

  testWidgets('About reads installed version and build, offers App Tour and no history', (tester) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'installedVersion');
      return {'version': '4.2.1', 'build': '12345'};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const MaterialApp(home: AboutDocsGridScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Current Version'), findsOneWidget);
    expect(find.text('4.2.1'), findsOneWidget);
    expect(find.text('Build 12345'), findsOneWidget);
    expect(find.text('App Tour'), findsOneWidget);
    expect(find.text('Version History'), findsNothing);
  });

  test('only fresh or pending first use opens the tour automatically', () {
    expect(AppTour.shouldOfferFirstLaunch(seen: false, pending: false, restorePromptShown: false), isTrue);
    expect(AppTour.shouldOfferFirstLaunch(seen: false, pending: false, restorePromptShown: true), isFalse);
    expect(AppTour.shouldOfferFirstLaunch(seen: false, pending: true, restorePromptShown: true), isTrue);
    expect(AppTour.shouldOfferFirstLaunch(seen: true, pending: true, restorePromptShown: true), isFalse);
  });

  test('pending first use remains eligible after recovery without a user response', () {
    expect(AppTour.shouldOfferFirstLaunch(seen: false, pending: true, restorePromptShown: true), isTrue);
    expect(TourAction.interrupted, isNot(TourAction.skip));
    expect(AppTour.shouldOfferFirstLaunch(seen: true, pending: false, restorePromptShown: true), isFalse);
  });

  test('shortened tour retains only the approved original steps in order', () {
    expect(AppTour.steps(includeProfile: true).map((step) => step.anchor).toList(),
      ['tour-library', 'home-organization-card', 'home-duplicate-files-card', 'tour-phone-tab', 'tour-grid-tab', 'tour-profile-timing', 'tour-profile-links', 'tour-profile-versions', 'tour-profile-notes', 'tour-settings-custom', 'tour-about']);
    expect(AppTour.steps(includeProfile: false).map((step) => step.anchor).toList(),
      ['tour-library', 'home-organization-card', 'home-duplicate-files-card', 'tour-phone-tab', 'tour-grid-tab', 'tour-settings-custom', 'tour-about']);
  });

  test('profile guidance is omitted when no real document exists', () {
    final empty = AppTour.steps(includeProfile: false);
    final populated = AppTour.steps(includeProfile: true);
    expect(empty.any((step) => step.page == 'profile'), isFalse);
    expect(populated.where((step) => step.page == 'profile'), hasLength(4));
    expect(populated.map((step) => step.anchor).toSet().length, populated.length);
  });

  testWidgets('spotlight resolves a real keyed control and blocks its action; skip returns', (tester) async {
    var taps = 0;
    TourAction? result;
    const targetKey = ValueKey<String>('actual-control');
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder: (context) {
      return Column(children: [
        TextButton(key: targetKey, onPressed: () => taps++, child: const Text('Existing action')),
        TextButton(onPressed: () async {
          final rect = await AppTour.locate(context, 'actual-control');
          if (!context.mounted || rect == null) return;
          result = await AppTour.present(context, rect,
            const TourStep('home', 'actual-control', 'Real control', 'Read-only guidance'),
            first: true, last: false, position: 1, total: 2);
        }, child: const Text('Start guide')),
      ]);
    }))));
    await tester.tap(find.text('Start guide'));
    await tester.pumpAndSettle();
    expect(find.text('Real control'), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.byKey(targetKey, skipOffstage: false)));
    await tester.pumpAndSettle();
    expect(taps, 0);
    await tester.tap(find.text('Skip tour'));
    await tester.pumpAndSettle();
    expect(result, TourAction.skip);
    await tester.tap(find.byKey(targetKey));
    expect(taps, 1);
  });
}
