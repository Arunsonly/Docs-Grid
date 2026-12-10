import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/documents/data/document_profile_repository.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  test('10k document profiles: expiry count, bounded links and notes with unchanged PDF identities', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await db.execute('CREATE TABLE documents (id TEXT PRIMARY KEY, name TEXT, storage_uri TEXT, deleted_at TEXT, metadata_json TEXT, expiry_date TEXT)');
      await db.execute('CREATE TABLE settings (key TEXT PRIMARY KEY, value_json TEXT, updated_at TEXT)');
      await db.execute('CREATE TABLE folders (id TEXT PRIMARY KEY, name TEXT, deleted_at TEXT)');
      final database=AppDatabase.forTesting(() async => db);
      final profile=DocumentProfileRepository(database:database);
      final quick=QuickAccessRepository(database:database);
      final batch=db.batch();
      for(var i=0;i<10000;i++) {
        batch.insert('documents',{'id':'d$i','name':'Document $i','storage_uri':'file:///d$i.pdf',
          'metadata_json':'{"favorite":true}','expiry_date':i%2==0?'2030-01-20':'2031-01-01'});
      }
      for(var i=0;i<24;i++) {
        batch.insert('folders',{'id':'f$i','name':'Folder $i'});
      }
      await batch.commit(noResult:true);
      final watch=Stopwatch()..start();
      for(var i=0;i<20;i++) {
        expect(await profile.upcomingCount(DateTime(2030,1,1)),5000);
      }
      final countMs=watch.elapsedMilliseconds;
      expect(countMs,lessThan(10000),reason:'Conservative hosted-runner budget for 20 queries');
      await profile.saveNotes('d0','Stable');
      for(var i=1;i<=200;i++) {
        await profile.setLink('d0','d$i',linked:true);
      }
      await expectLater(profile.setLink('d0','d201',linked:true),throwsStateError);
      final row=await profile.read('d0');
      expect(row.notes,'Stable');
      expect(row.links.length,200);
      expect((await profile.references(row.links)).length,200);
      for(var i=0;i<24;i++) {await quick.pin(QuickPin(PinKind.folder,'f$i'));}
      expect((await quick.list()).length,24);
      expect((await db.rawQuery('SELECT COUNT(*) AS total FROM documents')).single['total'],10000);
      expect((await db.query('documents',where:'id = ?',whereArgs:['d0'])).single['storage_uri'],'file:///d0.pdf');
      debugPrintSynchronously('DOCSGRID_MAJOR_SCALE documents=10000 expiry_20_queries_ms=$countMs links=200 pins=24');
    } finally {await db.close();}
  },timeout:const Timeout(Duration(minutes:2)));
}
