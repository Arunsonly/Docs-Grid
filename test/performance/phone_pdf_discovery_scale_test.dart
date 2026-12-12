import 'dart:io';

import 'package:docs_grid/core/storage/grid_storage_boundary.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_delta.dart';
import 'package:docs_grid/features/documents/data/phone_whatsapp_pdf_discovery.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('mixed physical tree: every unindexed PDF is found and indexed paths are deduplicated', () async {
    final temp = await Directory.systemTemp.createTemp('docsgrid_scan_bench_');
    final root = Directory(await temp.resolveSymbolicLinks());
    try {
      final indexed = <Map<String, Object?>>[];
      for (var folder = 0; folder < 40; folder++) {
        final relative = 'arbitrary_$folder/Private/nested';
        final dir = Directory('${root.path}/$relative');
        await dir.create(recursive: true);
        await File('${dir.path}/.nomedia').writeAsString('');
        await Future.wait([
          for (var i = 0; i < 50; i++)
            File('${dir.path}/item_$i.${i < 10 ? 'pdf' : 'txt'}')
                .writeAsString(i < 10 ? '%PDF-1.4' : 'fixture'),
        ]);
        for (var i = 0; i < 5; i++) {
          indexed.add({
            'name': 'item_$i.pdf', 'folderPath': 'Internal/$relative',
            'uri': 'content://media/external_primary/file/${folder * 5 + i}',
            'volumeName': 'external_primary', 'isDirectory': false,
          });
        }
      }

      // Three identical passes; fixture creation is excluded from the timing.
      // Report host wall time, not physical device CPU, battery or RAM.
      final times = <int>[];
      for (var run = 0; run < 3; run++) {
        final watch = Stopwatch()..start();
        final rows = await PhoneWhatsAppPdfDiscovery.supplement(
          roots: [{'uri': root.uri.toString(), 'name': 'Internal'}],
          volumes: const {}, indexed: indexed, boundary: GridStorageBoundary(),
        );
        watch.stop();
        times.add(watch.elapsedMicroseconds);
        expect(rows, hasLength(200));
        expect(rows.map((r) => r['uri']).toSet(), hasLength(200));
        expect(rows.every((r) => r['whatsappDirect'] == true), isTrue);
      }
      times.sort();
      debugPrintSynchronously('DOCSGRID_PHONE_SCALE physical_entries=2040 '
          'pdfs=400 indexed=200 missing=200 median_us=${times[1]} '
          'min_us=${times.first} max_us=${times.last}');
    } finally {
      await temp.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('10k index rows: one scoped update preserves every unrelated record identity', () {
    final existing = <Map<String, Object?>>[
      for (var i = 0; i < 10000; i++)
        {'uri': 'content://media/external_primary/file/$i',
          'volumeName': 'external_primary', 'name': '$i.pdf',
          'folderPath': 'Internal/Other', 'sizeBytes': 100},
    ];
    final updated = {...existing[5000], 'sizeBytes': 200};
    final watch = Stopwatch()..start();
    final delta = PhonePdfDelta.apply(
      existing: existing, updates: [updated],
      touchedMediaUris: [updated['uri'] as String], touchedLocalPaths: const [],
    );
    watch.stop();
    expect(delta.changed, isTrue);
    expect(delta.entries, hasLength(10000));
    expect(delta.removed, hasLength(1));
    expect(delta.added, hasLength(1));
    for (var i = 0; i < existing.length; i++) {
      if (i != 5000) expect(identical(delta.entries[i], existing[i]), isTrue);
    }
    expect(delta.entries[5000]['sizeBytes'], 200);
    debugPrintSynchronously('DOCSGRID_PHONE_SCALE index_rows=10000 '
        'scope=1 delta_us=${watch.elapsedMicroseconds}');
  });
}
