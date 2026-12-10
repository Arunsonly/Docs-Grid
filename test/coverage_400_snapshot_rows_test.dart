import 'package:docs_grid/features/tools/portable_snapshot_rows_validator.dart';
import 'package:flutter_test/flutter_test.dart';

const stamp = '2026-01-01T00:00:00.000Z';
Map<String, List<Map<String, Object?>>> fixture() => {
  'folders': [{'id':'f','name':'Folder','created_at':stamp,'updated_at':stamp}],
  'documents': [{'id':'d','name':'Policy','mime_type':'application/pdf','size_bytes':4,'created_at':stamp,'updated_at':stamp,'folder_id':'f','category_id':'c'}],
  'categories': [{'id':'c','name':'Insurance','created_at':stamp,'is_builtin':0}],
  'tags': [{'id':'t','name':'Important','created_at':stamp}],
  'reminders': [{'id':'r','title':'Renew','remind_at_utc':stamp,'next_fire_at_utc':stamp,'timezone_id':'UTC','created_at':stamp,'updated_at':stamp,'enabled':1,'document_id':'d'}],
  'history': [{'id':'h','action':'opened','created_at':stamp,'document_id':'d'}],
  'settings': [{'key':'theme','value_json':'true','updated_at':stamp}],
  'smart_collections': [{'id':'s','name':'Policies','query_text':'','created_at':stamp,'updated_at':stamp,'favorites_only':0,'recent_only':0}],
  'document_tags': [{'document_id':'d','tag_id':'t'}],
  'document_text_index': [{'document_id':'d','extracted_text':'Policy','indexed_at':stamp,'page_count':1}],
};

void main() {
  test('folders rejects missing identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['id'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders rejects blank identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['id'] = '  ';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders rejects non-text identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['id'] = 7;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders rejects duplicate identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.add(Map<String, Object?>.from(rows['folders']!.single));
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents rejects missing identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['id'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents rejects blank identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['id'] = '  ';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents rejects non-text identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['id'] = 7;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents rejects duplicate identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.add(Map<String, Object?>.from(rows['documents']!.single));
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories rejects missing identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['categories']!.single['id'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories rejects blank identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['categories']!.single['id'] = '  ';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories rejects non-text identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['categories']!.single['id'] = 7;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories rejects duplicate identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['categories']!.add(Map<String, Object?>.from(rows['categories']!.single));
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('tags rejects missing identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['tags']!.single['id'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('tags rejects blank identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['tags']!.single['id'] = '  ';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('tags rejects non-text identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['tags']!.single['id'] = 7;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('tags rejects duplicate identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['tags']!.add(Map<String, Object?>.from(rows['tags']!.single));
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders rejects missing identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['id'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders rejects blank identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['id'] = '  ';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders rejects non-text identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['id'] = 7;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders rejects duplicate identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.add(Map<String, Object?>.from(rows['reminders']!.single));
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('history rejects missing identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['history']!.single['id'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('history rejects blank identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['history']!.single['id'] = '  ';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('history rejects non-text identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['history']!.single['id'] = 7;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('history rejects duplicate identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['history']!.add(Map<String, Object?>.from(rows['history']!.single));
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections rejects missing identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['id'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections rejects blank identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['id'] = '  ';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections rejects non-text identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['id'] = 7;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections rejects duplicate identity', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.add(Map<String, Object?>.from(rows['smart_collections']!.single));
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.created_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['created_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.created_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['created_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.updated_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['updated_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.updated_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['updated_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.created_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['created_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.created_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['created_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.updated_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['updated_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.updated_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['updated_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories.created_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['categories']!.single['created_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories.created_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['categories']!.single['created_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('tags.created_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['tags']!.single['created_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('tags.created_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['tags']!.single['created_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.remind_at_utc rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['remind_at_utc'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.remind_at_utc rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['remind_at_utc'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.next_fire_at_utc rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['next_fire_at_utc'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.next_fire_at_utc rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['next_fire_at_utc'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.created_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['created_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.created_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['created_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.updated_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['updated_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.updated_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['updated_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('history.created_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['history']!.single['created_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('history.created_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['history']!.single['created_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('settings.updated_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['settings']!.single['updated_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('settings.updated_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['settings']!.single['updated_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.created_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['created_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.created_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['created_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.updated_at rejects malformed timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['updated_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.updated_at rejects missing timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['updated_at'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.expiry_date rejects malformed optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['expiry_date'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.expiry_date rejects numeric optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['expiry_date'] = 1700000000;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.last_opened_at rejects malformed optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['last_opened_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.last_opened_at rejects numeric optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['last_opened_at'] = 1700000000;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.deleted_at rejects malformed optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['deleted_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.deleted_at rejects numeric optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['deleted_at'] = 1700000000;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.deleted_at rejects malformed optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['deleted_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.deleted_at rejects numeric optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['deleted_at'] = 1700000000;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.recurrence_end_at rejects malformed optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['recurrence_end_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.recurrence_end_at rejects numeric optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['recurrence_end_at'] = 1700000000;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.snoozed_until rejects malformed optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['snoozed_until'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.snoozed_until rejects numeric optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['snoozed_until'] = 1700000000;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.completed_at rejects malformed optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['completed_at'] = 'not-a-date';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.completed_at rejects numeric optional timestamp', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['completed_at'] = 1700000000;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.size_bytes rejects negative integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['size_bytes'] = -1;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.size_bytes rejects missing integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['size_bytes'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.size_bytes rejects text integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['size_bytes'] = '1';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.enabled rejects negative integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['enabled'] = -1;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.enabled rejects missing integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['enabled'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.enabled rejects text integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['enabled'] = '1';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.favorites_only rejects negative integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['favorites_only'] = -1;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.favorites_only rejects missing integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['favorites_only'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.favorites_only rejects text integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['favorites_only'] = '1';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.recent_only rejects negative integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['recent_only'] = -1;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.recent_only rejects missing integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['recent_only'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections.recent_only rejects text integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['smart_collections']!.single['recent_only'] = '1';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('document_text_index.page_count rejects negative integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['document_text_index']!.single['page_count'] = -1;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('document_text_index.page_count rejects missing integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['document_text_index']!.single['page_count'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('document_text_index.page_count rejects text integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['document_text_index']!.single['page_count'] = '1';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories.is_builtin rejects negative integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['categories']!.single['is_builtin'] = -1;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories.is_builtin rejects missing integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['categories']!.single['is_builtin'] = null;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories.is_builtin rejects text integer', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['categories']!.single['is_builtin'] = '1';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.parent_id rejects unknown reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['parent_id'] = 'unrelated-id';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.parent_id rejects numeric reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['parent_id'] = 4;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.folder_id rejects unknown reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['folder_id'] = 'unrelated-id';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.folder_id rejects numeric reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['folder_id'] = 4;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.category_id rejects unknown reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['category_id'] = 'unrelated-id';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.category_id rejects numeric reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['category_id'] = 4;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('document_tags.document_id rejects unknown reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['document_tags']!.single['document_id'] = 'unrelated-id';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('document_tags.document_id rejects numeric reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['document_tags']!.single['document_id'] = 4;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('document_tags.tag_id rejects unknown reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['document_tags']!.single['tag_id'] = 'unrelated-id';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('document_tags.tag_id rejects numeric reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['document_tags']!.single['tag_id'] = 4;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.document_id rejects unknown reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['document_id'] = 'unrelated-id';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.document_id rejects numeric reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['document_id'] = 4;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('history.document_id rejects unknown reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['history']!.single['document_id'] = 'unrelated-id';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('history.document_id rejects numeric reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['history']!.single['document_id'] = 4;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('document_text_index.document_id rejects unknown reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['document_text_index']!.single['document_id'] = 'unrelated-id';
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('document_text_index.document_id rejects numeric reference', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['document_text_index']!.single['document_id'] = 4;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('categories refuses duplicate name across distinct rows', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    final row = Map<String, Object?>.from(rows['categories']!.single);
    row['id'] = 'second';
    row['name'] = (row['name'] as String).toUpperCase();
    rows['categories']!.add(row);
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('tags refuses duplicate name across distinct rows', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    final row = Map<String, Object?>.from(rows['tags']!.single);
    row['id'] = 'second';
    row['name'] = (row['name'] as String).toUpperCase();
    rows['tags']!.add(row);
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('settings refuses duplicate key across distinct rows', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    final row = Map<String, Object?>.from(rows['settings']!.single);
    
    rows['settings']!.add(row);
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('smart_collections refuses duplicate name across distinct rows', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    final row = Map<String, Object?>.from(rows['smart_collections']!.single);
    row['id'] = 'second';
    row['name'] = (row['name'] as String).toUpperCase();
    rows['smart_collections']!.add(row);
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.original_name rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['original_name'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.storage_uri rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['storage_uri'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.relative_path rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['relative_path'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.sha256 rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['sha256'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.source rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['source'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.metadata_json rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['metadata_json'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('documents.trash_operation_id rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['documents']!.single['trash_operation_id'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.storage_uri_or_relative_path rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['storage_uri_or_relative_path'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('folders.trash_operation_id rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['folders']!.single['trash_operation_id'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.note rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['note'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('reminders.recurrence_rule rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['reminders']!.single['recurrence_rule'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });

  test('history.details_json rejects non-text metadata', () {
    final rows = fixture();
    PortableSnapshotRowsValidator.validate(rows);
    rows['history']!.single['details_json'] = 17;
    expect(() => PortableSnapshotRowsValidator.validate(rows), throwsA(isA<FormatException>()));
  });
}
