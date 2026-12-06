import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/history/data/history_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(sqfliteFfiInit);

  test('visible activities are filtered before limit and hidden rows are retained', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await db.execute('CREATE TABLE documents (id TEXT PRIMARY KEY, name TEXT)');
      await db.execute('CREATE TABLE history (id TEXT PRIMARY KEY, document_id TEXT, action TEXT, details_json TEXT, created_at TEXT)');
      final repository = HistoryRepository(database: AppDatabase.forTesting(() async => db));
      for (final action in VisibleActivity.actions) {
        await db.insert('history', {'id': action, 'action': action,
          'created_at': '2026-01-01T00:00:00Z'});
      }
      for (var i = 0; i < 210; i++) {
        await db.insert('history', {'id': 'hidden-$i', 'action': 'opened',
          'created_at': '2026-12-01T00:00:00Z'});
      }
      final records = await repository.list();
      expect(records.map((r) => r.action).toSet(), VisibleActivity.actions.toSet());
      expect(await repository.list(limit: 3), hasLength(3));
      expect(await db.query('history'), hasLength(210 + VisibleActivity.actions.length));
    } finally {
      await db.close();
    }
  });

  test('successful activity logging uses the existing table and retains a name', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    try {
      await db.execute('CREATE TABLE documents (id TEXT PRIMARY KEY, name TEXT)');
      await db.execute('CREATE TABLE history (id TEXT PRIMARY KEY, document_id TEXT, action TEXT, details_json TEXT, created_at TEXT)');
      final database = AppDatabase.forTesting(() async => db);
      await ActivityLog.record(database, 'reminder_created', name: 'Insurance renewal');
      await ActivityLog.record(database, 'backup_restored', name: 'backup.zip');
      final records = await HistoryRepository(database: database).list();
      expect(records.map((r) => r.details['name']).toSet(),
          {'Insurance renewal', 'backup.zip'});
      // Missing history table cannot turn the primary action into a failure.
      await db.execute('DROP TABLE history');
      await ActivityLog.record(database, 'reminder_deleted', name: 'Test');
    } finally {
      await db.close();
    }
  });
}
