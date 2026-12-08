import 'dart:async';
import 'package:docs_grid/features/documents/data/document_profile_repository.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/documents/presentation/document_profile_screen.dart';
import 'package:docs_grid/features/reminders/data/reminder_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Profile extends DocumentProfileRepository {
  String notes = 'do it';
  DateTime? expiry = DateTime(2099, 12, 17);
  List<String> links = ['car', 'missing'];
  @override
  Future<({String notes, DateTime? expiry, List<String> links, List<String> versions})>
      read(String id) async => (notes: notes, expiry: expiry, links: links, versions: ['a', 'old']);
  @override
  Future<List<({String id, String name})>> references(List<String> members) async => [
    for (final id in members)
      if (id != 'missing') (id: id, name: id == 'a' ? '21_Marine Proposal Form' :
        id == 'old' ? 'Burglary_Policy' : 'CAR'),
  ];
  @override
  Future<void> saveNotes(String id, String value) async { notes = value; }
  @override
  Future<void> saveExpiry(String id, DateTime? day) async { expiry = day; }
  @override
  Future<void> setLink(String source, String target, {required bool linked}) async {
    if (linked) { links.add(target); } else { links.remove(target); }
  }
}

class _Reminders extends ReminderRepository {
  _Reminders({this.saved, this.fail = false});
  final ReminderRecord? saved;
  final bool fail;
  Completer<ReminderRecord?>? pending;
  @override
  Future<ReminderRecord?> findExpiryReminder(String documentId, String title) async {
    if (fail) throw StateError('unavailable');
    if (pending != null) return pending!.future;
    return saved;
  }
}

void main() {
  final document = DocumentRecord(id: 'a', name: '21_Marine Proposal Form',
    storagePath: 'file:///test.pdf', sizeBytes: 20, createdAt: DateTime(2026),
    isFavorite: false);
  Future<void> show(WidgetTester tester, _Profile profile, _Reminders reminders,
      {Brightness brightness = Brightness.light, double width = 390, double scale = 1}) async {
    tester.view.physicalSize = Size(width, 850);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(theme: ThemeData(brightness: brightness),
      home: DocumentProfileScreen(document: document, repository: profile,
        reminderRepository: reminders)));
    await tester.pumpAndSettle();
  }
  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(finder, 180, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
  }
  testWidgets('dashboard retains expiry, links, versions, notes and safe unlink',
      (tester) async {
    final profile = _Profile();
    await show(tester, profile, _Reminders());
    expect(find.byKey(const ValueKey('profile-document-hero')), findsOneWidget);
    expect(find.text('Open document'), findsOneWidget);
    expect(find.text('Expiry date'), findsOneWidget);
    expect(find.text('Not set'), findsOneWidget);
    expect(find.text('+ Set reminder'), findsOneWidget);
    await reveal(tester, find.text('Unavailable linked PDF'));
    expect(find.text('CAR.pdf'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove unavailable link'));
    await tester.pumpAndSettle();
    expect(find.text('This does not delete any PDF.'), findsOneWidget);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(profile.links, ['car']);
    await reveal(tester, find.text('Previous version'));
    expect(find.text('Current version'), findsOneWidget);
    await reveal(tester, find.text('Personal Notes'));
    await tester.tap(find.text('Personal Notes'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'updated note');
    await tester.tap(find.text('Save notes'));
    await tester.pumpAndSettle();
    expect(profile.notes, 'updated note');
    expect(tester.takeException(), isNull);
  });
  testWidgets('dark narrow large text shows saved reminder without overflow',
      (tester) async {
    final profile = _Profile();
    final reminder = ReminderRecord(id: 'r', title: 'Expiry: ${document.name}',
      note: null, remindAt: DateTime(2099, 12, 10, 9), enabled: true,
      status: 'scheduled', documentId: 'a', documentName: document.name,
      recurrenceRule: null);
    await show(tester, profile, _Reminders(saved: reminder),
      brightness: Brightness.dark, width: 320, scale: 1.4);
    await reveal(tester, find.text('View reminders'));
    expect(find.text('Saved'), findsOneWidget);
    await reveal(tester, find.text('Personal Notes'));
    expect(tester.takeException(), isNull);
  });
  testWidgets('slow reminder lookup does not block the profile or notes',
      (tester) async {
    final reminders = _Reminders()..pending = Completer<ReminderRecord?>();
    await show(tester, _Profile(), reminders);
    expect(find.text('Open document'), findsOneWidget);
    expect(find.text('Status unavailable'), findsOneWidget);
    await reveal(tester, find.text('Personal Notes'));
    expect(find.text('do it'), findsOneWidget);
    reminders.pending!.complete(null);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets('missing reminder status is honest and expiry can be cleared',
      (tester) async {
    final profile = _Profile();
    await show(tester, profile, _Reminders(fail: true));
    expect(find.text('Status unavailable'), findsOneWidget);
    await tester.tap(find.byTooltip('Remove expiry date'));
    await tester.pumpAndSettle();
    expect(find.text('The PDF and existing reminders will not be deleted.'), findsOneWidget);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(profile.expiry, isNull);
    expect(find.text('Set an expiry date first'), findsOneWidget);
  });
}
