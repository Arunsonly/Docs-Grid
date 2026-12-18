import 'package:docs_grid/features/documents/data/document_profile_repository.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/documents/presentation/document_expiry_screen.dart';
import 'package:docs_grid/features/documents/presentation/document_profile_screen.dart';
import 'package:docs_grid/features/documents/presentation/home_customisation_screen.dart';
import 'package:docs_grid/features/documents/presentation/quick_access_card.dart';
import 'package:flutter/material.dart';
import 'package:docs_grid/features/reminders/data/reminder_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The profile widget has a second read-only repository dependency.
class _Reminders extends ReminderRepository {
  @override
  Future<ReminderRecord?> findExpiryReminder(String documentId, String title) async => null;
}

class _Profile extends DocumentProfileRepository {
  String notes='Original note';
  @override
  Future<({String notes, DateTime? expiry, List<String> links, List<String> versions})> read(String id) async =>
      (notes:notes,expiry:DateTime(2030,1,1),links:<String>['b'],versions:<String>['a','b']);
  @override
  Future<List<({String id,String name})>> references(List<String> members) async =>
      [for(final id in members)(id:id,name:id=='a'?'Policy':'Previous policy')];
  @override
  Future<void> saveNotes(String id,String value) async { notes=value; }
  @override
  Future<List<Map<String,Object?>>> expiries() async => [
    {'id':'a','name':'Expired policy','expiry_date':'2029-12-31'},
    {'id':'b','name':'Renewal soon','expiry_date':'2030-01-31'},
    {'id':'c','name':'Active policy','expiry_date':'2030-02-01'},
  ];
}

class _Pins extends QuickAccessRepository {
  @override
  Future<List<QuickPin>> list() async => const [
    QuickPin(PinKind.folder,'correct-id',name:'Insurance'),
    QuickPin(PinKind.folder,'missing',name:'Deleted',available:false),
  ];
}

void main() {
  testWidgets('Home customization exposes six options and persists a toggle', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(HomeSections.load);
    await tester.pumpWidget(const MaterialApp(home:HomeCustomisationScreen()));
    await tester.pumpAndSettle();
    expect(find.byType(SwitchListTile),findsNWidgets(6));
    expect(find.widgetWithText(SwitchListTile,'Recent'),findsOneWidget);
    expect(find.widgetWithText(SwitchListTile,'Starred'),findsOneWidget);
    expect(find.text('Preview'),findsNothing);
    await tester.tap(find.widgetWithText(SwitchListTile,'Quick Access'));
    await tester.pumpAndSettle();
    expect(HomeSections.enabled.value.contains('quick_access'),isFalse);
    await tester.runAsync(HomeSections.load);
    expect(HomeSections.enabled.value.contains('quick_access'),isFalse);
    expect(HomeSections.enabled.value.length,5);
    await tester.pumpWidget(const SizedBox.shrink());
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(HomeSections.load);
  });

  testWidgets('Quick Access opens the correct stable identity; unavailable shortcut cannot open', (tester) async {
    final opened=<String>[];
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:QuickAccessCard(
      repository:_Pins(),onOpen:(pin) async {opened.add(pin.id);},
    ))));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Insurance'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Deleted'));
    await tester.pumpAndSettle();
    expect(opened,['correct-id']);
  });

  testWidgets('Document Profile displays relations and persists notes through the editor', (tester) async {
    final repository=_Profile();
    final document=DocumentRecord(id:'a',name:'Policy',storagePath:'file:///a.pdf',
        sizeBytes:10,createdAt:DateTime(2026),isFavorite:false);
    await tester.pumpWidget(MaterialApp(home:DocumentProfileScreen(document:document,repository:repository,reminderRepository:_Reminders())));
    await tester.pumpAndSettle();
    expect(find.text('Linked Documents'),findsOneWidget);
    await tester.scrollUntilVisible(find.text('Version History'),100);
    expect(find.text('Version History'),findsOneWidget);
    await tester.scrollUntilVisible(find.text('Personal Notes'),100);
    await tester.tap(find.text('Personal Notes'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField),'Renewal details');
    await tester.ensureVisible(find.text('Save notes'));
    await tester.tap(find.text('Save notes'));
    await tester.pumpAndSettle();
    expect(repository.notes,'Renewal details');
  });

  testWidgets('expiry filters show only correct group and exact boundary counts', (tester) async {
    await tester.pumpWidget(MaterialApp(home:DocumentExpiryScreen(
      repository:_Profile(),clock:()=>DateTime(2030,1,1))));
    await tester.pumpAndSettle();
    expect(find.text('Expired (1)'),findsOneWidget);
    expect(find.text('Next 30 days (1)'),findsOneWidget);
    expect(find.text('Active (1)'),findsOneWidget);
    await tester.tap(find.text('Next 30 days (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Renewal soon.pdf'),findsOneWidget);
    expect(find.text('Expired policy.pdf'),findsNothing);
    expect(find.text('Active policy.pdf'),findsNothing);
  });
}
