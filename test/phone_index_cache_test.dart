import 'dart:convert';

import 'package:docs_grid/core/storage/grid_storage_boundary.dart';
import 'package:docs_grid/features/documents/data/phone_index_cache.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_storage_summary.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const roots = 'file:///storage/emulated/0';
  final boundary = GridStorageBoundary(activeRootUri: '$roots/DocsGrid');
  final grid = boundary.signature;
  Map<String, Object?> pdf(int i) => {
    'uri': '$roots/Download/$i.pdf', 'name': '$i.pdf', 'sizeBytes': 1024,
  };

  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  test('preview survives reload without an index, is scoped and non-actionable', () async {
    final summary = PhonePdfStorageSummary.fromEntries([pdf(1), pdf(2)]);
    await PhoneIndexCache.saveSummary(prefs, roots, grid, true, summary);
    await prefs.reload();
    final result = PhoneIndexCache.readSummary(prefs, roots, grid, true)!;
    expect(result.pdfCount, 2);
    expect(result.knownBytes, 2048);
    expect(prefs.getString(PhoneIndexCache.summaryKey), isNot(contains('1.pdf')));
    expect(PhoneIndexCache.readSummary(prefs, 'other', grid, true), isNull);
    expect(PhoneIndexCache.readSummary(prefs, roots, 'other', true), isNull);
    expect(PhoneIndexCache.readSummary(prefs, roots, grid, false), isNull);
    expect(PhoneIndexCache.readSummary(prefs, roots, grid, null), isNull);
    await PhoneIndexCache.saveSummary(prefs, roots, grid, true, summary);
    await PhoneIndexCache.saveSummary(prefs, roots, grid, true,
      PhonePdfStorageSummary.fromEntries([{'isInaccessible': true}]));
    expect(prefs.containsKey(PhoneIndexCache.summaryKey), isFalse);
  });

  test('rejects corrupt, inconsistent and incomplete data but permits empty totals', () async {
    final empty = PhonePdfStorageSummary.fromEntries([]);
    await PhoneIndexCache.saveSummary(prefs, roots, grid, true, empty);
    expect(PhoneIndexCache.readSummary(prefs, roots, grid, true)!.pdfCount, 0);
    final good = jsonDecode(prefs.getString(PhoneIndexCache.summaryKey)!) as Map;
    for (final bad in [
      '{', '[]', jsonEncode({...good, 'bytes': -1}),
      jsonEncode({...good, 'count': '3'}), jsonEncode({...good, 'bytes': 1}),
      jsonEncode({...good, 'complete': false}),
    ]) {
      await prefs.setString(PhoneIndexCache.summaryKey, bad);
      expect(PhoneIndexCache.readSummary(prefs, roots, grid, true), isNull);
    }
  });

  test('small indexes preserve scope and delta counts including zero-byte PDFs', () async {
    final small = await PhoneIndexCache.prepare([pdf(1), pdf(2)], boundary);
    final raw = await PhoneIndexCache.encode(small.entries, roots, grid, {});
    expect(await PhoneIndexCache.decode(raw, 'changed', boundary), isNull);
    expect(await PhoneIndexCache.decode(raw, roots, GridStorageBoundary()), isNull);
    final view = (await PhoneIndexCache.decode(raw, roots, boundary))!;
    final next = view.summary.applyChanges(
      removed: view.entries, added: [{...pdf(3), 'sizeBytes': 0}],
      allEntries: [{...pdf(3), 'sizeBytes': 0}],
    );
    expect(next.pdfCount, 1);
    expect(next.knownBytes, 0);
    await expectLater(PhoneIndexCache.decode('{', roots, boundary),
        throwsFormatException);
  });

  test('10,000 PDFs round-trip through workers and exclude Grid and folder bytes', () async {
    final rows = List.generate(10000, pdf)
      ..add({...pdf(1), 'uri': '$roots/DocsGrid/1.pdf'})
      ..add({'isDirectory': true, 'name': 'Download', 'sizeBytes': 999});
    final view = await PhoneIndexCache.prepare(rows, boundary);
    expect(view.entries, hasLength(10001));
    expect(view.summary.knownBytes, 10240000);
    expect(view.summary.pdfCount, 10000);
    final raw = await PhoneIndexCache.encode(view.entries, roots, grid, {
      'primary': {'generation': 24},
    });
    expect(raw.length, greaterThan(65536));
    final restored = (await PhoneIndexCache.decode(raw, roots, boundary))!;
    expect(restored.entries.first, pdf(0));
    expect(restored.entries[9999], pdf(9999));
    expect(restored.summary.pdfCount, 10000);
    expect(restored.summary.knownBytes, view.summary.knownBytes);
    expect(restored.summary.complete, isTrue);
  });
}
