import 'dart:convert';

import 'package:docs_grid/core/storage/storage_location_service.dart';
import 'package:docs_grid/features/documents/data/duplicate_index.dart';
import 'package:docs_grid/features/documents/data/phone_direct_row.dart';
import 'package:docs_grid/features/documents/data/phone_media_row.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_delta.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_storage_summary.dart';
import 'package:docs_grid/features/documents/data/phone_shared_inventory.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _Row = Map<String, Object?>;

_Row _media(int id, {String volume = 'external_primary', int? generation}) => {
  'name': 'फ़ाइल $id.PDF',
  'uri': 'content://media/$volume/file/$id',
  'isDirectory': false,
  'sizeBytes': 4294967296 + id,
  'sizeKnown': true,
  'lastModified': 1794904000000,
  'folderPath': volume == 'external_primary'
      ? 'Internal/Download'
      : 'External storage 1',
  'volumeName': volume,
  'generationModified': ?generation,
};

void main() {
  for (final generation in <int?>[null, 0, 9007199254740993]) {
    test(
      'channel and cached MediaStore metadata round-trip generation $generation',
      () {
        final source = _media(43, volume: 'abcd-1234', generation: generation);
        final response = StorageLocationService.normalizePhonePdfIndexResponse({
          'entries': [source],
          'complete': true,
        });
        final inventory = PhoneSharedInventory.forStorage(Object());
        final rows = inventory.publish('sd', response['entries'] as List<_Row>);
        final row = rows.single;
        expect(row, isA<PhoneMediaRow>());
        expect(row.keys, orderedEquals(source.keys));
        expect(row.containsKey('generationModified'), generation != null);
        expect(row.containsKey('whatsappDirect'), isFalse);
        expect(row['whatsappDirect'], isNull);
        expect(row, source);
        expect(jsonEncode(row), jsonEncode(source));
        expect(
          DuplicateFile.phone(row)!.toJson(),
          DuplicateFile.phone(source)!.toJson(),
        );
        expect(PhoneMediaRow.tryCompact(row), same(row));
        final decoded = jsonDecode(jsonEncode(source)) as _Row;
        final restored = PhoneSharedInventory.forStorage(Object())
            .publish('sd', [decoded]);
        expect(restored.single, isA<PhoneMediaRow>());
        expect(restored.single, row);
        expect(inventory.publish('sd', [decoded]), same(rows));
        expect(() => row['name'] = 'changed', throwsUnsupportedError);
        expect(() => row.clear(), throwsUnsupportedError);
        expect(() => row.remove('uri'), throwsUnsupportedError);
        expect(() => row.updateAll((k, v) => null), throwsUnsupportedError);
      },
    );
  }

  test(
    'unrecognized, partial and non-MediaStore rows retain every original field',
    () {
      final source = _media(1);
      final inputs = <_Row>[
        {...source, 'isUnverified': true},
        {...source, 'isDirectory': true},
        {...source, 'sizeKnown': false, 'sizeBytes': 0},
        {...source, 'generationModified': null},
        {...source, 'generationModified': '1'},
        {...source, 'generationModified': 1, 'futureField': 9},
        {...source, 'sizeBytes': -1},
        {...source, 'uri': 'content://provider/tree/1'},
        {...source, 'uri': 'content://media/external_primary/file/a'},
        {...source, 'volumeName': 'abcd-1234'},
        {...source, 'folderPath': null},
        {...source, 'futureField': 2}..remove('lastModified'),
      ];
      final rows = PhoneSharedInventory.forStorage(Object())
          .publish('p', inputs);
      expect(rows, inputs);
      expect(rows.whereType<PhoneMediaRow>(), isEmpty);
      expect(PhonePdfStorageSummary.fromEntries([rows[2]]).complete, isFalse);
      inputs.first['name'] = 'later.pdf';
      expect(rows.first['name'], source['name']);
      expect(() => rows.first.clear(), throwsUnsupportedError);
    },
  );

  test('generation-only change, rename, move and deletion keep older snapshots intact', () {
    final inventory = PhoneSharedInventory.forStorage(Object());
    final raw = _media(1, generation: 1);
    final first = inventory.publish('p', [raw, _media(2)]);
    final uri = raw['uri'] as String;
    List<_Row> patch(List<_Row> previous, List<_Row> changes) {
      final delta = PhonePdfDelta.apply(
        existing: previous,
        updates: changes,
        touchedMediaUris: [uri],
        touchedLocalPaths: const [],
      );
      return inventory.publish('p', delta.entries);
    }

    expect(patch(first, [raw]), same(first));
    raw['generationModified'] = 2;
    final changed = patch(first, [raw]);
    expect(changed.first, isA<PhoneMediaRow>());
    expect(changed.first['generationModified'], 2);
    expect(first.first['generationModified'], 1);
    expect(changed.last, same(first.last));
    final moved = patch(changed, [
      {...raw, 'folderPath': 'Internal/Other', 'name': 'New.pdf'},
    ]);
    expect(moved.first['folderPath'], 'Internal/Other');
    expect(moved.first['name'], 'New.pdf');
    expect(moved.first['uri'], uri);
    expect(patch(moved, const []).single, same(first.last));
    expect(first.first['folderPath'], 'Internal/Download');
  });

  for (final count in [0, 5000, 10000]) {
    test(
      '10k shared rows with $count MediaStore PDFs keep cache and summary semantics',
      () {
        final data = List<_Row>.generate(
          10000,
          (i) => i < count
              ? _media(i, generation: i)
              : PhoneDirectRow(
                  'File$i.pdf',
                  'file:///storage/emulated/0/File$i.pdf',
                  'Internal',
                  'external_primary',
                  i,
                  100,
                ),
        );
        final inventory = PhoneSharedInventory.forStorage(Object());
        final shared = inventory.publish('p', data);
        expect(shared.whereType<PhoneMediaRow>().length, count);
        expect(shared.whereType<PhoneDirectRow>().length, 10000 - count);
        expect(inventory.publish('p', data), same(shared));
        final summary = PhonePdfStorageSummary.fromEntries(shared);
        expect(summary.knownBytes, 49995000 + 4294967296 * count);
        expect(summary.complete, isTrue);
        expect(
          PhonePdfStorageSummary.fromEntries(
            shared,
            inventoryComplete: false,
          ).complete,
          isFalse,
        );
        expect(jsonEncode(shared) == jsonEncode(data), isTrue);
      },
    );
  }
}
