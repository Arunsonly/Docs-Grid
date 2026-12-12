import 'package:docs_grid/features/documents/data/phone_shared_inventory.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Home and Phone share the identical 10k verified snapshot', () {
    final storage = Object();
    final inventory = PhoneSharedInventory.forStorage(storage);
    final rows = List.generate(10000, (i) => <String, Object?>{
      'uri': 'file:///storage/emulated/0/$i.pdf',
      'sizeBytes': i,
    });
    final home = inventory.publish('primary:grid', rows);
    final phone = PhoneSharedInventory.forStorage(storage).publish(
      'primary:grid', rows.map((row) => Map<String, Object?>.of(row)).toList(),
    );
    expect(identical(home, phone), isTrue);
    expect(home, hasLength(10000));
    expect(() => home.first['sizeBytes'] = 9, throwsUnsupportedError);
    expect(() => home.clear(), throwsUnsupportedError);
    rows.first['sizeBytes'] = 9;
    expect(home.first['sizeBytes'], 0);
  });

  test('scoped updates reuse unchanged records without stale rows', () {
    final inventory = PhoneSharedInventory.forStorage(Object());
    final first = inventory.publish('scope', [
      {'uri': 'a', 'sizeBytes': 1},
      {'uri': 'b', 'sizeBytes': 2},
      {'uri': 'c', 'sizeBytes': 3},
    ]);
    final next = inventory.publish('scope', [
      {'uri': 'a', 'sizeBytes': 1},
      {'uri': 'c', 'sizeBytes': 4},
    ]);
    expect(next, hasLength(2));
    expect(identical(next.first, first.first), isTrue);
    expect(next.last['sizeBytes'], 4);
    expect(first.last['sizeBytes'], 3);
    expect(next.any((row) => row['uri'] == 'b'), isFalse);
  });

  test('new permission scope and storage service cannot reuse old records', () {
    final first = PhoneSharedInventory.forStorage(Object());
    final second = PhoneSharedInventory.forStorage(Object());
    final rows = <Map<String, Object?>>[{'uri': 'a'}];
    final old = first.publish('old', rows);
    final fresh = first.publish('new', rows);
    expect(identical(old.first, fresh.first), isFalse);
    expect(identical(fresh, second.publish('new', rows)), isFalse);
  });
}
