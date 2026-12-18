import 'package:docs_grid/features/reminders/data/reminder_repository.dart';
import 'package:docs_grid/features/reminders/presentation/reminder_inbox_sheet.dart';
import 'package:docs_grid/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

ReminderRecord reminder({
  required String id,
  required String title,
  required DateTime at,
  String? documentId,
  String? documentName,
  String? recurrenceRule,
  DateTime? snoozedUntil,
  bool enabled = true,
  String status = 'scheduled',
}) => ReminderRecord(
  id: id,
  title: title,
  note: 'Review the document',
  remindAt: at,
  enabled: enabled,
  status: status,
  documentId: documentId,
  documentName: documentName,
  recurrenceRule: recurrenceRule,
  snoozedUntil: snoozedUntil,
);

class _InboxRepository extends ReminderRepository {
  _InboxRepository(this.items);
  final List<ReminderRecord> items;
  @override
  Future<List<ReminderRecord>> list() async => List.of(items);
  @override
  Future<void> setEnabled(ReminderRecord reminder,bool enabled) async {
    items.removeWhere((r)=>r.id==reminder.id);
  }
  @override
  Future<void> complete(String id) async {items.removeWhere((r)=>r.id==id);}
  @override
  Future<void> delete(String id) async {items.removeWhere((r)=>r.id==id);}
}

void main() {


  testWidgets('ABC cancel reminder deletion keeps the item in the inbox',(t) async {
    final repo=_InboxRepository([reminder(id:'r',title:'Retain',at:DateTime.now())]);
    await t.pumpWidget(MaterialApp(home:Scaffold(body:ReminderInboxSheet(
      reminders:repo.list(),repository:repo,onOpenDocument:(_){},onOpenAll:(){}))));
    await t.pumpAndSettle();
    await t.tap(find.byType(PopupMenuButton<String>));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    expect(find.text('Retain'),findsOneWidget);
    expect(repo.items,hasLength(1));
  });

  testWidgets('ABC reminder snooze sends correct id and duration then closes', (t) async {
    final repo=_Snooze([reminder(id:'r1',title:'Due',at:DateTime.now())]);
    var changed=0;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: Builder(builder:(ctx)=>
      TextButton(onPressed:()=>showModalBottomSheet<void>(context:ctx,isScrollControlled:true,
        builder:(_)=>ReminderInboxSheet(reminders:repo.list(),repository:repo,
          onChanged:()=>changed++,onOpenDocument:(_){},onOpenAll:(){})),child:const Text('Bell'))))));
    await t.tap(find.text('Bell'));
    await t.pumpAndSettle();
    for(final pair in [('15 minutes',15),('1 hour',60),('1 day',1440),('1 week',10080)]) {
      await t.tap(find.byType(PopupMenuButton<String>));
      await t.pumpAndSettle();
      await t.tap(find.text('Snooze'));
      await t.pumpAndSettle();
      await t.tap(find.text(pair.$1));
      await t.pumpAndSettle();
      expect(repo.last,('r1',pair.$2));
    }
    expect(changed,4);
    await t.tap(find.byTooltip('Close reminders'));
    await t.pumpAndSettle();
    expect(find.text('Document reminders'),findsNothing);
    expect(find.text('Bell'),findsOneWidget);
  });

  testWidgets('bell menu removes disabled, completed and deleted reminders immediately',(tester) async {
    final repo=_InboxRepository([
      reminder(id:'a',title:'Disable this',at:DateTime.now()),
      reminder(id:'b',title:'Complete this',at:DateTime.now()),
      reminder(id:'c',title:'Delete this',at:DateTime.now()),
    ]);
    var changes=0;
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:ReminderInboxSheet(
      reminders:repo.list(),repository:repo,onChanged:()=>changes++,
      onOpenDocument:(_){},onOpenAll:(){},
    ))));
    await tester.pumpAndSettle();
    for(final item in [('a','Disable','Disable this'),('b','Mark completed','Complete this'),('c','Delete','Delete this')]) {
      await tester.tap(find.descendant(of:find.byKey(ValueKey('reminder-inbox-${item.$1}')),
        matching:find.byType(PopupMenuButton<String>)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(item.$2));
      await tester.pumpAndSettle();
      if(item.$1=='c'){
        await tester.tap(find.widgetWithText(FilledButton,'Delete'));
        await tester.pumpAndSettle();
      }
      expect(find.text(item.$3),findsNothing);
    }
    expect(changes,3);
    expect(find.text('No active reminders.'),findsOneWidget);
  });

  test('badge counts due one-time reminders but not disabled/completed/upcoming',
      () {
    final now = DateTime(2026, 11, 24, 9);
    final items = [
      reminder(id: 'due', title: 'Policy due', at: now),
      reminder(id: 'next', title: 'Upcoming policy',
          at: now.add(const Duration(hours: 1))),
      reminder(id: 'disabled', title: 'Disabled', at: now,
          enabled: false),
      reminder(id: 'completed', title: 'Done', at: now,
          status: 'completed'),
      reminder(id: 'repeat', title: 'Recurring', at: now,
          recurrenceRule: 'daily'),
      reminder(id:'snoozed',title:'Snoozed',at:now,snoozedUntil:now.add(const Duration(hours:1))),
    ];
    expect(ReminderInboxSheet.dueCount(items, now), 1);
  });

  test('Phone and Grid Back navigate to Home without exiting app', () {
    expect(DocsGridHome.destinationAfterStorageBack(0), 1);
    expect(DocsGridHome.destinationAfterStorageBack(2), 1);
    expect(DocsGridHome.destinationAfterStorageBack(1), 1);
  });

  testWidgets('bell inbox opens associated PDF and has a manage fallback',
      (tester) async {
    var openedId = '';
    var openedReminders = false;
    final items = [
      reminder(
        id: 'policy',
        title: 'Renew policy',
        at: DateTime.now().add(const Duration(days: 1)),
        documentId: 'pdf-123',
        documentName: 'Policy 123',
      ),
      reminder(
        id: 'general',
        title: 'Call client',
        at: DateTime.now().add(const Duration(days: 2)),
      ),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (context) => ElevatedButton(
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          builder: (_) => ReminderInboxSheet(
            reminders: Future.value(items),
            onOpenDocument: (id) => openedId = id,
            onOpenAll: () => openedReminders = true,
          ),
        ),
        child: const Text('Open bell'),
      ))),
    ));
    await tester.tap(find.text('Open bell'));
    await tester.pumpAndSettle();
    expect(find.text('Document reminders'), findsOneWidget);
    expect(find.text('Renew policy'), findsOneWidget);
    expect(find.textContaining('PDF: Policy 123.pdf'), findsOneWidget);
    await tester.tap(find.text('Renew policy'));
    await tester.pumpAndSettle();
    expect(openedId, 'pdf-123');

    await tester.tap(find.text('Open bell'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Call client'));
    await tester.pumpAndSettle();
    expect(openedReminders, isTrue);
  });
}

class _Snooze extends _InboxRepository {
  _Snooze(super.items);
  (String,int)? last;
  @override
  Future<void> snooze(ReminderRecord reminder,{Duration duration=const Duration(days:1)}) async {
    last=(reminder.id,duration.inMinutes);
  }
}
