import 'dart:convert';
import 'dart:io';

import 'package:docs_grid/features/tools/pdf_share_staging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('valid PDF filenames retain Unicode, spaces and extension casing', () {
    expect(sharedPdfName('Motor Policy.pdf'), 'Motor Policy.pdf');
    expect(sharedPdfName('बीमा पॉलिसी.pdf'), 'बीमा पॉलिसी.pdf');
    expect(sharedPdfName('दावा – 2026 (Final).PDF'), 'दावा – 2026 (Final).PDF');
    expect(sharedPdfName('Insurance'), 'Insurance.pdf');
    expect(sharedPdfName(''), 'Document.pdf');
    expect(sharedPdfName('.pdf'), 'Document.pdf');
    expect(sharedPdfName('../a.pdf'), '.._a.pdf');
    expect(sharedPdfName(r'Folder\a.pdf'), 'Folder_a.pdf');
    final long = sharedPdfName(List.filled(120, 'क').join());
    expect(utf8.encode(long).length, lessThanOrEqualTo(255));
    expect(long.endsWith('.pdf'), isTrue);
  });

  test('batch collisions never replace another original name', () {
    expect(sharedPdfNames([
      'Policy.pdf', 'Policy.pdf', 'Policy (2).pdf', 'policy.PDF',
      'बीमा.pdf', 'बीमा.pdf',
    ]), [
      'Policy.pdf', 'Policy (3).pdf', 'Policy (2).pdf', 'policy (4).PDF',
      'बीमा.pdf', 'बीमा (2).pdf',
    ]);
  });

  test('private share sessions keep filenames separate and source untouched', () async {
    final cache = await Directory.systemTemp.createTemp('docsgrid-share-test-');
    try {
      final original = File(p.join(cache.path, 'original.pdf'));
      await original.writeAsString('%PDF-1.4\nsource');
      final a = await PdfShareStaging.create(cache);
      final b = await PdfShareStaging.create(cache);
      final first = a.target('बीमा पॉलिसी.pdf');
      final second = b.target('बीमा पॉलिसी.pdf');
      await original.copy(first.path);
      await original.copy(second.path);
      expect(p.basename(first.path), 'बीमा पॉलिसी.pdf');
      expect(p.basename(second.path), 'बीमा पॉलिसी.pdf');
      expect(first.path, isNot(second.path));
      expect(() => a.target('../outside.pdf'), throwsArgumentError);
      await a.discard();
      expect(await first.exists(), isFalse);
      expect(await second.readAsString(), '%PDF-1.4\nsource');
      expect(await original.readAsString(), '%PDF-1.4\nsource');
    } finally {
      await cache.delete(recursive: true);
    }
  });

  test('single and batch sharing use the same verified staged name pipeline', () {
    final source = File('lib/features/tools/document_tools_service.dart').readAsStringSync();
    final start = source.indexOf('Future<void> shareStoredPdf(');
    final end = source.indexOf('Future<void> shareFile(', start);
    expect(start, greaterThanOrEqualTo(0));
    expect(end, greaterThan(start));
    final share = source.substring(start, end);
    expect(share, contains('_shareNamedPdfs([storageUri], [displayName]'));
    expect(share, contains('_shareNamedPdfs(storageUris, displayNames'));
    expect(share, contains('sharedPdfNames(displayNames)'));
    expect(share, contains('copyPdfToPath('));
    expect(share, contains('destinationPath: target.path'));
    expect(share, contains("XFile(target.path, mimeType: 'application/pdf')"));
    expect(share, isNot(contains('source.delete(')));
    expect(share, isNot(contains('source.rename(')));
    expect(share, contains('if (!dispatchStarted) await staging.discard()'));
  });
}
