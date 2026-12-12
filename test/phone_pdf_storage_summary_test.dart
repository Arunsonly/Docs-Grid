import 'dart:io';
import 'package:docs_grid/core/storage/grid_storage_boundary.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_storage_summary.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_delta.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> pdf(String name, int size) => {
  'name': name, 'uri': 'file:///storage/emulated/0/Download/$name',
  'isDirectory': false, 'sizeBytes': size, 'sizeKnown': true,
};

void main() {
  test('counts PDF bytes only and ignores directory aggregates and other files', () {
    final summary = PhonePdfStorageSummary.fromEntries([
      pdf('A.pdf', 1024), pdf('B.PDF', 2048), pdf('empty.pdf', 0),
      {'name': 'Download', 'isDirectory': true, 'sizeBytes': 3072},
      {'name': 'video.mp4', 'sizeBytes': 900000},
    ]);
    expect(summary.knownBytes, 3072);
    expect(summary.complete, isTrue);
  });

  test('existing Grid boundary excludes managed files, not same-named PDFs', () {
    final boundary = GridStorageBoundary(activeRootUri: 'file:///storage/emulated/0/DocsGrid');
    final entries = boundary.filterEntries([
      pdf('same.pdf', 1024),
      {...pdf('same.pdf', 1024), 'uri': 'file:///storage/emulated/0/DocsGrid/same.pdf'},
    ]);
    expect(PhonePdfStorageSummary.fromEntries(entries).knownBytes, 1024);
  });

  test('unknown sizes and inaccessible roots never become complete totals', () {
    for (final entry in <Map<String, Object?>>[
      {...pdf('unknown.pdf', 0), 'sizeKnown': false},
      {...pdf('unknown.pdf', 0), 'sizeBytes': null},
      pdf('invalid.pdf', -1),
      {'isDirectory': true, 'isInaccessibleSummary': true},
      {'isDirectory': true, 'isSizeIncomplete': true},
    ]) {
      final summary = PhonePdfStorageSummary.fromEntries([pdf('known.pdf', 4), entry]);
      expect(summary.knownBytes, 4);
      expect(summary.complete, isFalse);
    }
    expect(PhonePdfStorageSummary.fromEntries([]).knownBytes, 0);
    expect(PhonePdfStorageSummary.fromEntries([]).complete, isTrue);
  });

  test('partial discovery cannot certify a zero or cached byte total', () {
    final empty = PhonePdfStorageSummary.fromEntries([], inventoryComplete: false);
    expect(empty.knownBytes, 0);
    expect(empty.complete, isFalse);
    final cached = PhonePdfStorageSummary.fromEntries([
      {...pdf('cached.pdf', 12), 'isUnverified': true},
      pdf('fresh.pdf', 3),
    ]);
    expect(cached.knownBytes, 15);
    expect(cached.complete, isFalse);
  });

  test('existing delta additions, deletions and size changes update the total', () {
    final a = pdf('A.pdf', 10);
    final b = pdf('B.pdf', 20);
    final c = pdf('C.pdf', 30);
    final patch = PhonePdfDelta.apply(
      existing: [a,b], updates: [pdf('A.pdf', 15),c],
      touchedMediaUris: [a['uri'] as String, b['uri'] as String, c['uri'] as String],
      touchedLocalPaths: [],
    );
    expect(PhonePdfStorageSummary.fromEntries(patch.entries).knownBytes, 45);
    expect(patch.changed, isTrue);
  });

  test('incremental size summary applies only removed and added rows', () {
    final a = pdf('A.pdf', 10);
    final b = pdf('B.pdf', 20);
    final c = pdf('C.pdf', 30);
    final patch = PhonePdfDelta.apply(
      existing: [a, b], updates: [pdf('A.pdf', 15), c],
      touchedMediaUris: [a['uri'] as String, b['uri'] as String, c['uri'] as String],
      touchedLocalPaths: [],
    );
    final next = PhonePdfStorageSummary.fromEntries([a, b]).applyChanges(
      removed: patch.removed, added: patch.added, allEntries: patch.entries,
    );
    expect(next.knownBytes, 45);
    expect(next.complete, isTrue);
    final unknown = {...pdf('unknown.pdf', 0), 'sizeKnown': false};
    final partial = next.applyChanges(
      removed: [], added: [unknown], allEntries: [...patch.entries, unknown],
    );
    expect(partial.knownBytes, 45);
    expect(partial.complete, isFalse);
  });

  test('large existing index sums without storage calls or folder double counting', () {
    final entries = List.generate(10000, (i) => pdf('$i.pdf', 1024));
    expect(PhonePdfStorageSummary.fromEntries(entries).knownBytes, 10240000);
  });

  test('Home summary is computed on index publication, not in build or StatFs', () {
    final source = File('lib/features/documents/presentation/documents_screen.dart').readAsStringSync();
    expect(source, contains("title: 'Phone PDFs'"));
    expect(source, contains('value: _phonePdfStorageLabel'));
    expect(source, isNot(contains('storage.phoneStorageUsage()')));
    expect(source, contains('_publishPhonePdfStorage();'));
    expect(source, contains('if (_phoneScanLoading) return'));
  });
}
