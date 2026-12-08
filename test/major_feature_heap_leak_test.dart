import 'package:docs_grid/features/documents/data/document_profile_repository.dart';
import 'package:docs_grid/features/documents/data/document_repository.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:docs_grid/features/documents/presentation/document_profile_screen.dart';
import 'package:docs_grid/features/documents/presentation/quick_access_card.dart';
import 'package:docs_grid/features/documents/presentation/home_customisation_screen.dart';
import 'package:flutter/material.dart';
import 'package:docs_grid/features/reminders/data/reminder_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:leak_tracker_flutter_testing/leak_tracker_flutter_testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Pins extends QuickAccessRepository {
  @override
  Future<List<QuickPin>> list() async => const [
    QuickPin(PinKind.folder,'fixture',name:'Fixture folder'),
  ];
}

// The profile widget has a second read-only repository dependency.
class _Reminders extends ReminderRepository {
  @override
  Future<ReminderRecord?> findExpiryReminder(String documentId, String title) async => null;
}

class _Profile extends DocumentProfileRepository {
  @override
  Future<({String notes, DateTime? expiry,List<String> links,List<String> versions})> read(String id) async =>
      (notes:'Fixture note',expiry:null,links:<String>[],versions:<String>[]);
  @override
  Future<void> saveNotes(String id,String value) async {}
}

void main() {
  testWidgets('repeated profile editor and Home card lifecycles release tracked Dart objects',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(HomeSections.load);
    final document=DocumentRecord(id:'fixture',name:'Fixture',storagePath:'file:///fixture.pdf',
        sizeBytes:1,createdAt:DateTime(2026),isFavorite:false);
    for(var i=0;i<10;i++) {
      await tester.pumpWidget(MaterialApp(home:Scaffold(body:QuickAccessCard(
        repository:_Pins(),onOpen:(_) async {},
      ))));
      await tester.pumpAndSettle();
      expect(find.text('Fixture folder'),findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(MaterialApp(home:DocumentProfileScreen(
        document:document,repository:_Profile(),reminderRepository:_Reminders(),
      )));
      await tester.pumpAndSettle();
      final notes = find.text('Personal Notes');
      await tester.scrollUntilVisible(notes,100);
      // A built ListView child can still lie below the viewport after the
      // profile layout grows. Ensure it is actually visible before tapping.
      await tester.ensureVisible(notes);
      await tester.pumpAndSettle();
      expect(notes.hitTestable(),findsOneWidget);
      await tester.tap(notes);
      await tester.pumpAndSettle();
      expect(find.byType(TextField),findsOneWidget);
      await tester.enterText(find.byType(TextField),'Edited fixture');
      await tester.ensureVisible(find.text('Save notes'));
      await tester.tap(find.text('Save notes'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    }
    // Let pending debounce and route animations complete before the
    // leak-tracker evaluates disposal and GC for tracked Flutter objects.
    await tester.pump(const Duration(seconds:1));
    expect(tester.takeException(),isNull);
  }, experimentalLeakTesting: LeakTesting.settings);
}
