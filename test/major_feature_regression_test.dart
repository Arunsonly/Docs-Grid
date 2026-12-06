import 'dart:convert';
import 'dart:math';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/documents/data/document_profile_repository.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Database db;
  late DocumentProfileRepository profile;
  late QuickAccessRepository pins;
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('CREATE TABLE documents (id TEXT PRIMARY KEY, name TEXT, folder_id TEXT, storage_uri TEXT, deleted_at TEXT, metadata_json TEXT, expiry_date TEXT)');
    await db.execute('CREATE TABLE folders (id TEXT PRIMARY KEY, name TEXT, parent_id TEXT, deleted_at TEXT, created_at TEXT, updated_at TEXT)');
    await db.execute('CREATE TABLE settings (key TEXT PRIMARY KEY, value_json TEXT, updated_at TEXT)');
    final database = AppDatabase.forTesting(() async => db);
    profile = DocumentProfileRepository(database: database);
    pins = QuickAccessRepository(database: database);
    for (final id in ['a','b','c']) {
      await db.insert('documents',{'id':id,'name':id,'storage_uri':'file:///$id.pdf',
        'metadata_json':'{"favorite":true,"source_marker":"keep"}'});
    }
    for (final id in ['root','child']) {
      await db.insert('folders',{'id':id,'name':id,
        'parent_id':id=='child'?'root':null,
        'created_at':'2026-01-01T00:00:00Z','updated_at':'2026-01-01T00:00:00Z'});
    }
  });
  tearDown(() async => db.close());

  test('concurrent notes and links preserve unrelated metadata and document bytes', () async {
    await Future.wait([
      profile.saveNotes('a','Renewal'),
      profile.setLink('a','b',linked:true),
      profile.saveExpiry('a',DateTime(2030,1,1)),
    ]);
    final result=await profile.read('a');
    expect(result.notes,'Renewal');
    expect(result.links,['b']);
    expect(result.expiry,DateTime(2030,1,1));
    final row=(await db.query('documents',where:'id = ?',whereArgs:['a'])).single;
    expect(row['storage_uri'],'file:///a.pdf');
    expect(jsonDecode(row['metadata_json'] as String)['source_marker'],'keep');
  });

  test('self links and version conflicts fail atomically; soft delete and restore keep history', () async {
    await expectLater(profile.setLink('a','a',linked:true),throwsArgumentError);
    await profile.setLink('a','b',linked:true);
    await profile.addVersion('a','b',newer:true);
    await expectLater(profile.addVersion('a','b',newer:true),throwsStateError);
    await db.update('documents',{'deleted_at':'2030-01-01'},where:'id = ?',whereArgs:['b']);
    expect(await profile.references(['b']),isEmpty);
    await expectLater(profile.addVersion('c','b',newer:true),throwsStateError);
    expect((await profile.read('c')).versions,isEmpty);
    await db.update('documents',{'deleted_at':null,'name':'renamed','folder_id':'child'},
        where:'id = ?',whereArgs:['b']);
    expect((await profile.references(['b'])).single.name,'renamed');
    expect((await profile.read('b')).versions,['b','a']);
    expect((await profile.read('a')).links,['b']);
  });

  test('expiry boundary includes day 30 timestamps, excludes trash, and uses calendar days', () async {
    final today=DateTime(2030,1,1);
    await profile.saveExpiry('a',today);
    await db.update('documents',{'expiry_date':'2030-01-31T23:59:59Z'},where:'id = ?',whereArgs:['b']);
    await profile.saveExpiry('c',DateTime(2030,2,1));
    expect(await profile.upcomingCount(today),2);
    expect(DocumentProfileRepository.expiryStatus('2029-12-31',today),'expired');
    expect(DocumentProfileRepository.expiryStatus('2030-01-31T23:59:59Z',today),'soon');
    expect(DocumentProfileRepository.expiryStatus('2030-02-01',today),'active');
    expect(DocumentProfileRepository.expiryStatus('2030-02-31',today),'unknown');
    await db.update('documents',{'deleted_at':'2030-01-01'},where:'id = ?',whereArgs:['a']);
    expect(await profile.upcomingCount(today),1);
  });

  test('expiry reminder dates across month/year boundaries and past times', () {
    final now=DateTime(2029,12,1);
    final expiry=DateTime(2030,1,5);
    for (final lead in [0,7,15,30]) {
      expect(DocumentProfileRepository.reminderDate(expiry,lead,now),
          DateTime(2030,1,5-lead,9));
    }
    expect(DocumentProfileRepository.reminderDate(expiry,7,expiry),isNull);
    expect(()=>DocumentProfileRepository.reminderDate(expiry,1,now),throwsArgumentError);
  });

  test('shortcut resolves renamed and moved folders by identity; cycles and trash cannot open', () async {
    await pins.pin(const QuickPin(PinKind.folder,'child'));
    expect((await pins.folderPath('child')).map((f)=>f.id),['root','child']);
    await db.update('folders',{'name':'Updated','parent_id':null},where:'id = ?',whereArgs:['child']);
    expect((await pins.list()).single.name,'Updated');
    expect((await pins.folderPath('child')).single.id,'child');
    await db.update('folders',{'parent_id':'child'},where:'id = ?',whereArgs:['child']);
    await expectLater(pins.folderPath('child'),throwsStateError);
    await db.update('folders',{'parent_id':null,'deleted_at':'2030-01-01'},where:'id = ?',whereArgs:['child']);
    expect((await pins.list()).single.available,isFalse);
    await expectLater(pins.folderPath('child'),throwsStateError);
    await pins.unpin(const QuickPin(PinKind.folder,'child'));
    expect((await db.query('folders')).length,2);
  });

  test('SQLITE_FULL during a notes update preserves prior metadata and PDF identity', () async {
    await profile.saveNotes('a','Original');
    final before=(await db.query('documents',where:'id = ?',whereArgs:['a'])).single;
    final pages=(await db.rawQuery('PRAGMA page_count')).single.values.single as int;
    await db.rawQuery('PRAGMA max_page_count = $pages');
    await expectLater(profile.saveNotes('a',List.filled(20000,'x').join()),
        throwsA(isA<DatabaseException>()));
    expect((await db.query('documents',where:'id = ?',whereArgs:['a'])).single,before);
    expect((await profile.read('a')).notes,'Original');
    await db.rawQuery('PRAGMA max_page_count = 1073741823');
    await profile.saveNotes('a','Recovered');
    expect((await profile.read('a')).notes,'Recovered');
    expect(await db.rawQuery('PRAGMA integrity_check'),[{'integrity_check':'ok'}]);
  });

  test('mid-version write failure rolls back all group members', () async {
    await profile.saveNotes('a','Keep');
    final before=await db.query('documents',orderBy:'id');
    await db.execute("""CREATE TRIGGER fail_version BEFORE UPDATE OF metadata_json ON documents
        WHEN OLD.id = 'a' BEGIN SELECT RAISE(ABORT, 'Injected write failure'); END""");
    await expectLater(profile.addVersion('a','b',newer:true),throwsA(isA<DatabaseException>()));
    expect(await db.query('documents',orderBy:'id'),before);
    await db.execute('DROP TRIGGER fail_version');
    await profile.addVersion('a','b',newer:true);
    expect((await profile.read('a')).versions,['b','a']);
    expect((await profile.read('a')).notes,'Keep');
  });

  test('seeded mixed metadata restore never retains unmapped or self links', () {
    final random=Random(20261206);
    for(var n=0;n<300;n++) {
      final candidates=<Object?>['a','b','c','unknown',null,42,''];
      final links=List.generate(random.nextInt(30),(_)=>candidates[random.nextInt(candidates.length)]);
      final raw=jsonEncode({'linked_documents_v1':links,'document_versions_v1':links,
          'personal_notes_v1':'unchanged','favorite':true});
      final restored=DocumentProfileRepository.decodeMetadata(
          DocumentProfileRepository.remapMetadata(raw,{'a':'A','b':'B','c':'C'},'A'));
      final mappedLinks=DocumentProfileRepository.ids(restored['linked_documents_v1']);
      expect(mappedLinks.toSet().difference({'B','C'}),isEmpty);
      expect(mappedLinks.length,mappedLinks.toSet().length);
      final versions=DocumentProfileRepository.ids(restored['document_versions_v1']);
      expect(versions.toSet().difference({'A','B','C'}),isEmpty);
      if(versions.isNotEmpty) {
        expect(versions,contains('A'));
        expect(versions.length,greaterThanOrEqualTo(2));
      }
      expect(restored['personal_notes_v1'],'unchanged');
      expect(restored['favorite'],isTrue);
    }
  });

  test('concurrent shortcut writes deduplicate without losing either pin', () async {
    await Future.wait([
      pins.pin(const QuickPin(PinKind.folder,'root')),
      pins.pin(const QuickPin(PinKind.folder,'child')),
      pins.pin(const QuickPin(PinKind.folder,'root')),
    ]);
    expect((await pins.list()).map((p)=>p.id).toSet(),{'root','child'});
    await expectLater(pins.reorder([const QuickPin(PinKind.folder,'root')]),throwsStateError);
    expect((await pins.list()).length,2);
  });
}
