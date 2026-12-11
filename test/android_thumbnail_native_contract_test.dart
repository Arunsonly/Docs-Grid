import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Grid PDFs use Android Open with and an app-readable URI', () {
    final native = File('platform/android/MainActivity.kt').readAsStringSync();
    final storage = File('lib/core/storage/storage_location_service.dart')
        .readAsStringSync();
    final workflow = File('.github/workflows/flutter-ci.yml').readAsStringSync();
    final folders = File('lib/features/folders/presentation/folders_screen.dart')
        .readAsStringSync();
    final documents = File('lib/features/documents/presentation/documents_screen.dart')
        .readAsStringSync();
    final collections = File(
      'lib/features/documents/presentation/smart_collections_screen.dart',
    ).readAsStringSync();
    final tools = File('lib/features/tools/document_tools_screen.dart')
        .readAsStringSync();

    expect(native, contains('FileProvider.getUriForFile('));
    expect(native, contains('ClipData.newUri(contentResolver, "PDF", viewUri)'));
    expect(native, contains('startActivity(intent)'));
    expect(native, isNot(contains('Intent.createChooser(intent, "Open PDF")')));
    expect(native, contains('Intent.ACTION_VIEW'));
    expect(native, contains('Intent.FLAG_GRANT_READ_URI_PERMISSION'));
    expect(native, contains('staged.parentFile != sharedCache'));
    expect(workflow, contains('docsgrid_grid_pdf_paths.xml'));
    expect(workflow, contains('<cache-path name="grid_pdf" path="docsgrid_grid_pdf/" />'));

    expect(storage, contains("await copyPdfToPath("));
    expect(storage, contains("'gridPdf': true"));
    // The production singleton still selects the actual OS. Only a separately
    // constructed test instance can exercise a different platform.
    expect(storage, contains('instance = StorageLocationService._();'));
    expect(storage, contains('StorageLocationService._([this._testPlatform]);'));
    expect(storage, contains('final TargetPlatform? _testPlatform;'));
    expect(storage, contains(RegExp(
      r'bool get _isAndroid => _testPlatform == null\s*\? Platform\.isAndroid\s*:\s*_testPlatform == TargetPlatform\.android;',
    )));
    expect(storage, contains('if (gridPdf && _isAndroid)'));
    // The retired OCR tools menu no longer exposes a PDF-opening action.
    // Retain the same chooser contract for every remaining Grid PDF entry point.
    for (final screen in [folders, documents, collections]) {
      expect(screen, contains('gridPdf: true'));
      expect(screen, isNot(contains('DocumentPdfViewerScreen(')));
    }
    // Backup and Recovery must not resurrect the retired OCR opening routes.
    expect(tools, isNot(contains('_openSearchResult(')));
    expect(tools, isNot(contains('DocumentPdfViewerScreen(')));
    expect(tools, isNot(contains('openPdf(')));
    expect(tools, contains("Text('Emergency Recovery')"));
    expect(folders, isNot(contains('_openGridPdf(')));
    // Phone Storage retains its original, non-Grid opening path.
    expect(documents, contains('Future<void> _openExternalStoragePdf('));
    expect(documents, contains('StorageLocationService.instance.openPdf(uri);'));
  });

  test('Phone restore preserves mtime before publishing and indexing verified bytes', () {
    final native = File('platform/android/MainActivity.kt').readAsStringSync();
    final repository = File('lib/features/documents/data/document_repository.dart').readAsStringSync();
    final start = native.indexOf('private fun copyPrivateFileToStorage(');
    final end = native.indexOf('private fun copyStorageFileToPrivatePath(', start);
    expect(start, greaterThan(-1));
    expect(end, greaterThan(start));
    final code = native.substring(start, end);
    final verification = code.indexOf('fileSha256(source).contentEquals(fileSha256(temporary))');
    final timestamp = code.indexOf('temporary.setLastModified(originalLastModifiedMillis)');
    final publish = code.indexOf('temporary.renameTo(destination)');
    final index = code.indexOf('MediaScannerConnection.scanFile(');
    expect(verification, greaterThan(-1));
    expect(timestamp, greaterThan(verification));
    expect(publish, greaterThan(timestamp));
    expect(index, greaterThan(publish));
    expect(repository, contains('originalLastModifiedMillis: origin.originalLastModifiedMillis'));
  });

  test('thumbnail probe is read-only and separate from duplicate verification', () {
    final native = File('platform/android/MainActivity.kt').readAsStringSync();
    final start = native.indexOf('private fun thumbnailSourceRevision(');
    final end = native.indexOf('private fun duplicateStamp(', start);
    expect(start, greaterThan(-1));
    expect(end, greaterThan(start));
    final probe = native.substring(start, end);
    expect(probe, contains('fileForUri(uri, allowAppPrivate = true)'));
    expect(probe, contains('Os.fstat(it.fileDescriptor)'));
    expect(probe, contains('OsConstants.S_ISREG'));
    expect(probe, contains('stat.st_ctime'));
    expect(probe, contains('System.currentTimeMillis() - newest < 2000L'));
    expect(probe, isNot(contains('digest(')));
    expect(probe, isNot(contains('outputStream(')));
  });

  test('Android PDF preview copy can verify its private staging file', () {
    final source = File('platform/android/MainActivity.kt').readAsStringSync();
    final start = source.indexOf('"copyPdfToPath" -> {');
    final end = source.indexOf('"sha256Pdf" -> {', start);
    expect(start, greaterThan(-1));
    expect(end, greaterThan(start));
    final copyCode = source.substring(start, end);
    expect(copyCode, contains('openPdfSource(source, allowAppPrivateFile = true)'));
    expect(copyCode, contains('digest(source, allowAppPrivateFile = true)'));
    expect(copyCode, contains(
        'digest(Uri.fromFile(temporary), allowAppPrivateFile = true)'));
  });
}
