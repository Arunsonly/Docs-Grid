import 'dart:convert';
import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/documents/data/quick_access_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('pins remap without retaining IDs that could point to unrelated folders', () {
    final row = {'key':QuickAccessRepository.settingsKey,'value_json':jsonEncode([
      {'kind':'folder','id':'old'}, {'kind':'tag','id':'unknown'},
      {'kind':'category','id':'c'}, {'kind':'collection','id':'builtin-collection-untagged'}
    ])};
    final mapped = QuickAccessRepository.remapSetting(row,
      folders:{'old':'new'}, categories:{'c':'c2'}, tags:{}, collections:{});
    expect(QuickAccessRepository.decode(mapped['value_json']).map((p) => p.key).toList(),
      ['folder:new','category:c2','collection:builtin-collection-untagged']);
  });

  test('pins are deduplicated, reordered and removed without mutating folders', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await db.execute('CREATE TABLE settings (key TEXT PRIMARY KEY, value_json TEXT, updated_at TEXT)');
      await db.execute('CREATE TABLE folders (id TEXT PRIMARY KEY, name TEXT, deleted_at TEXT)');
      await db.insert('folders', {'id':'a','name':'A'});
      await db.insert('folders', {'id':'b','name':'B'});
      final repo = QuickAccessRepository(database: AppDatabase.forTesting(() async => db));
      const a = QuickPin(PinKind.folder,'a'), b = QuickPin(PinKind.folder,'b');
      await repo.pin(a); await repo.pin(a); await repo.pin(b);
      expect((await repo.list()).map((p) => p.id).toList(),['a','b']);
      await repo.reorder([b,a]);
      expect((await repo.list()).map((p) => p.id).toList(),['b','a']);
      await repo.unpin(a);
      expect((await repo.list()).single.id,'b');
      expect((await db.query('folders')).length,2);
    } finally { await db.close(); }
  });
}
