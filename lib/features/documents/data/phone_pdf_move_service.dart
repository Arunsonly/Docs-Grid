import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/storage/storage_location_service.dart';
import 'phone_whatsapp_pdf_discovery.dart';

/// Moves one Phone-owned PDF to an already-granted Phone directory.
///
/// The Grid database and its files are not involved. A verified destination
/// exists before the original is removed; failure leaves the original intact.
class PhonePdfMoveService {
  const PhonePdfMoveService();

  static String? _localPath(String uri) {
    if (uri.startsWith('/')) return p.normalize(uri);
    final parsed = Uri.tryParse(uri);
    return parsed?.scheme == 'file' ? p.normalize(parsed!.toFilePath()) : null;
  }

  Future<String> move({
    required String sourceUri,
    required String displayName,
    required String destinationFolderUri,
  }) async {
    if (sourceUri.isEmpty || destinationFolderUri.isEmpty ||
        displayName.isEmpty || displayName == '.' || displayName == '..' ||
        p.basename(displayName) != displayName ||
        !displayName.toLowerCase().endsWith('.pdf')) {
      throw ArgumentError('Select a valid PDF and Phone destination folder.');
    }
    // Neither the built-in top-level Grid location nor a separately chosen
    // shared Grid folder is a valid Phone Move destination.
    final storage = StorageLocationService.instance;
    if (StorageLocationService.isRestrictedPhoneMoveDestination(destinationFolderUri) ||
        (await storage.gridStorageBoundary())
            .isManagedPath(destinationFolderUri)) {
      throw StateError('Choose a Phone folder outside DocsGrid and Recycle Bin.');
    }
    final sourcePath = _localPath(sourceUri);
    final parentPath = _localPath(destinationFolderUri);
    if (sourcePath != null && parentPath != null &&
        p.dirname(sourcePath) == parentPath) {
      throw StateError('This PDF is already in the selected folder.');
    }
    // Use the live source, not a potentially stale list row or a Recent event.
    final originalModified = await storage.phonePdfLastModifiedMillis(sourceUri);
    if (Platform.isAndroid && originalModified == null) {
      throw StateError('Cannot verify the original PDF date. The file was kept.');
    }
    final sourceDigest = await storage.sha256Pdf(sourceUri);
    String? destinationUri;
    var verifiedDistinct = false;
    try {
      destinationUri = await storage.copyPdf(
        sourceUri: sourceUri,
        parentUri: destinationFolderUri,
        name: displayName,
        originalLastModifiedMillis: originalModified,
      );
      if (await storage.samePhysicalPdf(
        sourceUri: sourceUri, otherUri: destinationUri,
      )) {
        throw StateError(
          'The destination refers to the original PDF. Nothing was deleted.',
        );
      }
      verifiedDistinct = true;
      if (await storage.sha256Pdf(destinationUri) != sourceDigest) {
        throw StateError('The Phone destination failed SHA-256 verification.');
      }
      if (originalModified != null) {
        final saved = await storage.phonePdfLastModifiedMillis(destinationUri);
        // MediaStore reports seconds, while local files can retain milliseconds.
        if (saved == null || saved ~/ 1000 != originalModified ~/ 1000) {
          throw StateError('This folder did not preserve the original PDF date. The original was kept.');
        }
      }
    } catch (_) {
      // Clean up ONLY a proven-independent, newly-created destination.
      // If identity is unknown, never risk deleting the original file.
      if (verifiedDistinct && destinationUri != null) {
        try { await storage.deletePdf(destinationUri); } catch (_) {}
      }
      rethrow;
    }
    try {
      // A writer may have replaced the original during destination verification.
      // Retain both versions on any uncertainty.
      if (await storage.sha256Pdf(sourceUri) != sourceDigest ||
          (originalModified != null &&
              await storage.phonePdfLastModifiedMillis(sourceUri) != originalModified)) {
        throw StateError('The source changed during Move. Both versions were kept.');
      }
      await storage.deletePdf(sourceUri);
    } catch (error) {
      // The provider may have deleted the source before reporting an error.
      // Keep the VERIFIED destination copy in all cases.
      throw StateError(
        'The destination PDF was verified and kept, but Android could not '
        'confirm removal of the Phone original: $error',
      );
    }
    // The next Phone scan may precede MediaStore registration, especially
    // for a new, unwatched folder. Give direct discovery the actual final
    // file (including any collision suffix), never an inferred filename.
    if (Platform.isAndroid && destinationUri.startsWith('file:')) {
      final path = _localPath(destinationUri);
      if (path != null) {
        PhoneWhatsAppPdfDiscovery.noteDiscoveryHints(pdfPaths: [path]);
      }
    }
    return destinationUri;
  }
}
