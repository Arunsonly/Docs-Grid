import 'dart:convert';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/documents/data/document_profile_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('notes and expiry preserve existing document metadata and PDF path', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await db.execute('CREATE TABLE documents (id TEXT PRIMARY KEY, name TEXT, storage_uri TEXT, deleted_at TEXT, metadata_json TEXT, expiry_date TEXT)');
      await db.insert('documents', {'id':'a','name':'Policy','storage_uri':'file:///policy.pdf',
        'metadata_json':'{"favorite":true,"import_id":"original"}'});
      final repository = DocumentProfileRepository(database: AppDatabase.forTesting(() async => db));
      await repository.saveNotes('a','Renewal details');
      await repository.saveExpiry('a',DateTime(2027,1,15));
      final row = (await db.query('documents')).single;
      expect(row['storage_uri'],'file:///policy.pdf');
      expect(jsonDecode(row['metadata_json'] as String),{
        'favorite':true,'import_id':'original','personal_notes_v1':'Renewal details'});
      expect(row['expiry_date'],'2027-01-15');
      expect((await repository.read('a')).notes,'Renewal details');
      await repository.saveNotes('a','');
      expect(jsonDecode((await db.query('documents')).single['metadata_json'] as String),
        {'favorite':true,'import_id':'original'});
      await db.update('documents',{'deleted_at':'2027-01-01'});
      expect(repository.saveNotes('a','changed'),throwsStateError);
      expect(await repository.expiries(),isEmpty);
    } finally { await db.close(); }
  });

  test('relationship remapping drops unmapped and self links and preserves notes', () {
    final input = jsonEncode({'favorite':true,'personal_notes_v1':'keep',
      'linked_documents_v1':['oldA','oldB','missing'],
      'document_versions_v1':['oldB','oldA','missing']});
    final result = DocumentProfileRepository.remapMetadata(input,
        {'oldA':'newA','oldB':'newB'},'newA') as String;
    expect(jsonDecode(result), {'favorite':true,'personal_notes_v1':'keep',
      'linked_documents_v1':['newB'],'document_versions_v1':['newB','newA']});
  });

  test('version order and link edits do not delete files or overwrite notes', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await db.execute('CREATE TABLE documents (id TEXT PRIMARY KEY, name TEXT, deleted_at TEXT, metadata_json TEXT, expiry_date TEXT)');
      for (final id in ['a','b','c']) {
        await db.insert('documents',{'id':id,'name':id,'metadata_json':'{"favorite":true}'});
      }
      final repository = DocumentProfileRepository(database: AppDatabase.forTesting(() async => db));
      await repository.saveNotes('a','keep');
      await repository.setLink('a','b',linked:true);
      await repository.addVersion('a','b',newer:true);
      await repository.addVersion('a','c',newer:false);
      expect((await repository.read('a')).versions,['b','a','c']);
      expect((await repository.read('c')).versions,['b','a','c']);
      expect((await repository.read('a')).links,['b']);
      await repository.removeVersion('a','b');
      expect((await repository.read('b')).versions,isEmpty);
      expect((await repository.read('a')).versions,['a','c']);
      expect((await repository.read('a')).notes,'keep');
      expect((await db.query('documents')).length,3);
    } finally { await db.close(); }
  });

  test('invalid legacy metadata cannot silently be replaced', () {
    expect(() => DocumentProfileRepository.decodeMetadata('{broken'),throwsFormatException);
    expect(() => DocumentProfileRepository.decodeMetadata('[]'),throwsFormatException);
  });
}
