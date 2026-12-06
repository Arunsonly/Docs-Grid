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

  test('invalid legacy metadata cannot silently be replaced', () {
    expect(() => DocumentProfileRepository.decodeMetadata('{broken'),throwsFormatException);
    expect(() => DocumentProfileRepository.decodeMetadata('[]'),throwsFormatException);
  });
}
