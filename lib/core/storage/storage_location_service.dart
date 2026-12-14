import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'old_docsgrid_source_discovery.dart';
import 'grid_storage_boundary.dart';

/// A best-effort change hint; unknown providers require full reconciliation.
class StorageChangeNotice {
  const StorageChangeNotice({
    this.mediaUris = const [],
    this.paths = const [],
    this.discoveryPaths = const [],
    this.rediscoverNoMedia = false,
    this.requiresFullRefresh = true,
  });

  final List<String> mediaUris;
  final List<String> paths;
  final List<String> discoveryPaths;
  final bool rediscoverNoMedia;
  final bool requiresFullRefresh;

  static StorageChangeNotice fromPlatform(Object? raw) {
    if (raw is! Map) return const StorageChangeNotice();
    final uris = raw['mediaUris'] is List
        ? (raw['mediaUris'] as List).whereType<String>().toList(growable: false)
        : <String>[];
    final paths = raw['paths'] is List
        ? (raw['paths'] as List).whereType<String>().toList(growable: false)
        : <String>[];
    return StorageChangeNotice(
      mediaUris: uris,
      paths: paths,
      discoveryPaths: raw['discoveryPaths'] is List
          ? (raw['discoveryPaths'] as List).whereType<String>().toList(growable: false)
          : const [],
      rediscoverNoMedia: raw['rediscoverNoMedia'] == true,
      requiresFullRefresh: raw['requiresFullRefresh'] != false ||
          raw['rediscoverNoMedia'] == true ||
          (raw['discoveryPaths'] is List && (raw['discoveryPaths'] as List).isNotEmpty) ||
          (uris.isEmpty && paths.isEmpty),
    );
  }
}

enum GridPdfReferenceKind {
  /// This is only a syntactically supported address, not proof the bytes exist.
  possibleFile,
  /// Backup metadata without physical bytes; manual SHA-256 relink required.
  missingFile,
  unsupported,
}

class StorageLocationService {
  StorageLocationService._([this._testPlatform]);
  static final StorageLocationService instance = StorageLocationService._();

  // A separate instance for host-side native-channel contract tests.
  // The production singleton always reads dart:io's actual operating system.
  @visibleForTesting
  StorageLocationService.forTesting(TargetPlatform platform) : this._(platform);

  final TargetPlatform? _testPlatform;
  bool get _isAndroid => _testPlatform == null
      ? Platform.isAndroid : _testPlatform == TargetPlatform.android;
  bool get _isIOS => _testPlatform == null
      ? Platform.isIOS : _testPlatform == TargetPlatform.iOS;
  static const MethodChannel _channel = MethodChannel('docsgrid/storage');
  static const EventChannel _changesChannel = EventChannel('docsgrid/storage_changes');

  /// Classify the saved Grid address without modifying files or SQLite.
  /// PDF row names, cached previews and size are not evidence that the
  /// underlying bytes still exist. The caller must open/verify the source.
  static GridPdfReferenceKind gridPdfReferenceKind(String? saved) {
    final value = saved?.trim() ?? '';
    if (value.isEmpty || value.startsWith('missing://')) {
      return GridPdfReferenceKind.missingFile;
    }
    if (value.startsWith('/') || value.startsWith('content://') ||
        value.startsWith('file://')) {
      return GridPdfReferenceKind.possibleFile;
    }
    return GridPdfReferenceKind.unsupported;
  }

  /// The event is a hint, not a deletion instruction. Unknown events reconcile.
  // Share one native EventChannel subscription across Home, Phone and Grid.
  // Creating a new receiveBroadcastStream per listener replaces the native
  // event sink; cancellation of one tab can then silence all other tabs.
  // The broadcast stream starts on its first listener and stops on its last.
  late final Stream<StorageChangeNotice> _storageChanges =
      _changesChannel.receiveBroadcastStream()
          .map<StorageChangeNotice>(StorageChangeNotice.fromPlatform);

  Stream<StorageChangeNotice> get storageChanges => _storageChanges;

  /// Only an explicit native NOT_FOUND result permits creating a provider child.
  /// Permission, provider and I/O failures must propagate without side effects.
  static bool isNotFoundError(Object error) =>
      error is PlatformException && error.code == 'NOT_FOUND';

  /// Converts the native access-check response into a stable, testable shape.
  /// Unknown native values fail closed instead of being treated as available.
  static Map<String, String> normalizeAccessStatus(
    Map<String, dynamic>? value,
  ) {
    const allowedStatuses = {
      'available',
      'not_configured',
      'revoked',
      'unsupported',
    };
    final rawStatus = value?['status'];
    final status = rawStatus is String && allowedStatuses.contains(rawStatus)
        ? rawStatus
        : 'unknown';
    final rawMessage = value?['message'];
    final message = rawMessage is String && rawMessage.isNotEmpty
        ? rawMessage
        : 'Storage access could not be verified.';
    final rawName = value?['name'];
    return {
      'status': status,
      'message': message,
      if (rawName is String && rawName.isNotEmpty) 'name': rawName,
    };
  }

  /// Recognizes only the former writable DocsGrid roots, not the canonical root.
  static bool isLegacyDocsGridStorageLocation(String? value) {
    if (value == null || value.isEmpty) return false;
    String decoded;
    try { decoded = Uri.decodeComponent(value); } catch (_) { decoded = value; }
    final normalized = decoded.replaceAll('\\', '/').toLowerCase();
    // SAF tree document IDs use the form "primary:Android/media/DocsGrid",
    // so Android's segment may follow a colon rather than a slash.
    // The previous package-less media folder is legacy; the new
    // com.docsgrid.mobile folder must never be treated as legacy.
    return RegExp(r'(?:^|[:/])android/media/com\.docsgrid(?:/|$)')
            .hasMatch(normalized) ||
        normalized.contains('android/media/docsgrid') ||
        normalized.contains('/docsgrid/pdfs');
  }

  static bool isCanonicalPortableRootUri(String? value) {
    if (value == null || value.isEmpty) return false;
    String decoded;
    try { decoded = Uri.decodeComponent(value); } catch (_) { decoded = value; }
    final normalized = decoded.replaceAll('\\', '/').toLowerCase();
    // Match the full installed-package segment, not its shorter old prefix.
    // Both local file paths and decoded SAF document IDs are supported.
    return RegExp(r'(?:^|[:/])android/media/com\.docsgrid\.mobile(?:/|$)')
        .hasMatch(normalized);
  }

  // A late permission grant can wake Home, Phone and background work together.
  // Share the read-only discovery result before any of them initializes storage.
  final _firstLaunchProbe = FirstLaunchStorageProbe();
  bool _firstLaunchStorageResolved = false;

  Future<Map<String, String>?> discoverFirstLaunchStorage({bool retryFailed = false}) =>
      _firstLaunchProbe.run(() async {
        if (!await hasAllFilesAccess()) {
          throw StateError('Storage permission is required before discovery.');
        }
        return _discoverOldDocsGridStorage(strict: true);
      }, retryFailed: retryFailed);

  Future<void> _inspectBeforePortableSetup() async {
    if (!_isAndroid || _firstLaunchStorageResolved) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('docsgrid_restore_prompt_shown') == true) {
      _firstLaunchStorageResolved = true;
      return;
    }
    if (!await hasAllFilesAccess()) return;
    try {
      await discoverFirstLaunchStorage();
    } catch (_) {
      // An unsuccessful inspection must never be classified as fresh.
      // Keep ordinary storage/manual recovery usable; the first-launch UI
      // retains its pending decision and may retry when access is available.
    }
    _firstLaunchStorageResolved = true;
  }

  Future<Map<String, String>> portableDataLocations() async {
    if (!_isAndroid && !_isIOS) {
      throw UnsupportedError('Portable folder storage is not supported on this platform.');
    }
    await _inspectBeforePortableSetup();
    final value = await _channel.invokeMapMethod<String, dynamic>('getPortableDataLocations');
    if (value == null ||
        value['databaseUri'] is! String ||
        value['recoveryUri'] is! String ||
        value['libraryUri'] is! String) {
      throw StateError('DocsGrid portable data folders are not configured.');
    }
    final locations = <String, String>{
      'databaseUri': value['databaseUri'] as String,
      'recoveryUri': value['recoveryUri'] as String,
      'libraryUri': value['libraryUri'] as String,
      if (value['documentsUri'] is String)
        'documentsUri': value['documentsUri'] as String,
      if (value['rootUri'] is String) 'rootUri': value['rootUri'] as String,
      if (value['legacyRootUri'] is String) 'legacyRootUri': value['legacyRootUri'] as String,
      if (value['sharedUri'] is String) 'sharedUri': value['sharedUri'] as String,
      if (value['backupsUri'] is String) 'backupsUri': value['backupsUri'] as String,
      if (value['fullBackupsUri'] is String) 'fullBackupsUri': value['fullBackupsUri'] as String,
      if (value['databaseBackupsUri'] is String) 'databaseBackupsUri': value['databaseBackupsUri'] as String,
      if (value['restoreReportsUri'] is String) 'restoreReportsUri': value['restoreReportsUri'] as String,
      if (value['restoreCheckpointsUri'] is String) 'restoreCheckpointsUri': value['restoreCheckpointsUri'] as String,
      if (value['tempUri'] is String) 'tempUri': value['tempUri'] as String,
      if (value['logsUri'] is String) 'logsUri': value['logsUri'] as String,
      if (value['exportsUri'] is String) 'exportsUri': value['exportsUri'] as String,
      if (value['thumbnailsUri'] is String) 'thumbnailsUri': value['thumbnailsUri'] as String,
      if (value['cacheUri'] is String) 'cacheUri': value['cacheUri'] as String,
      if (value['pagePreviewsUri'] is String) 'pagePreviewsUri': value['pagePreviewsUri'] as String,
      if (value['searchIndexUri'] is String) 'searchIndexUri': value['searchIndexUri'] as String,
      if (value['folderIndexUri'] is String) 'folderIndexUri': value['folderIndexUri'] as String,
    };
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('docsgrid_portable_locations_v1', jsonEncode(locations));
    } catch (_) {
      // Background automation may fall back safely when no path cache exists.
    }
    return locations;
  }

  /// Inspect only the known managed roots, without initializing any of them.
  /// Manual recovery retains its existing nullable, best-effort contract.
  Future<Map<String, String>?> discoverOldDocsGridStorage() async {
    if (!_isAndroid || !await hasAllFilesAccess()) return null;
    return _discoverOldDocsGridStorage(strict: false);
  }

  Future<Map<String, String>?> _discoverOldDocsGridStorage({required bool strict}) async {
    final values = await _channel.invokeListMethod<String>('getOldDocsGridRoots');
    final installEpochMs = await _channel.invokeMethod<int>('getDocsGridInstallTime');
    if (values == null || values.isEmpty || installEpochMs == null || installEpochMs <= 0) {
      if (strict) throw StateError('Previous DocsGrid storage could not be inspected.');
      return null;
    }
    final roots = <Directory>[];
    for (final raw in values) {
      final uri = Uri.parse(raw);
      if (uri.scheme != 'file') {
        if (strict) throw StateError('Invalid managed recovery root.');
        continue;
      }
      final directory = Directory(uri.toFilePath());
      if (!roots.any((existing) => existing.path == directory.path)) {
        roots.add(directory);
      }
    }
    return OldDocsGridSourceDiscovery.findIn(roots,
        strict: strict,
        currentInstallAtUtc:
            DateTime.fromMillisecondsSinceEpoch(installEpochMs, isUtc: true));
  }

  Future<Map<String, String>> cachedPortableDataLocations() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('docsgrid_portable_locations_v1');
    if (raw == null) return const <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const <String, String>{};
      return decoded.map<String, String>((key, value) =>
          MapEntry(key.toString(), value.toString()));
    } catch (_) {
      return const <String, String>{};
    }
  }

  /// Replace foreground FileObserver hints with verified discovery paths.
  /// Native code rechecks permissions and containment. Unsupported platforms
  /// and providers continue to use the existing reconciliation path.
  Future<int> updateLocalPdfWatchDirectories(List<String> paths) async {
    if (!_isAndroid) return 0;
    try {
      return await _channel.invokeMethod<int>('updateLocalPdfWatchDirectories', {
        'paths': paths,
      }) ?? 0;
    } catch (_) {
      // A failed observer is not proof that a document does not exist.
      return 0;
    }
  }

  /// Read only MediaStore version/generation tokens, never PDF rows.
  Future<Map<String, Object?>> phonePdfVolumeSnapshot() async {
    if (!_isAndroid) return const {};
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'phonePdfVolumeSnapshot',
    );
    if (raw == null || raw['complete'] != true || raw['volumes'] is! Map) {
      return const {};
    }
    return Map<String, Object?>.from(raw['volumes'] as Map);
  }

  final _phoneIndexInFlight = <String, Future<Map<String, Object?>>>{};

  /// One in-flight query per boundary. Read-only consumers share the same
  /// frozen rows; callers requiring mutable maps retain the original contract.
  Future<Map<String, Object?>> queryPhonePdfIndex({
    String scope = '',
    bool sharedReadOnly = false,
  }) async {
    if (!_isAndroid) {
      throw UnsupportedError('MediaStore indexing is available on Android only.');
    }
    final current = _phoneIndexInFlight.putIfAbsent(scope, _readPhonePdfIndex);
    try {
      final snapshot = await current;
      if (sharedReadOnly) return snapshot;
      final entries = snapshot['entries'] as List<Map<String, Object?>>;
      final volumes = snapshot['volumes'] as Map<String, Object?>;
      return {
        'entries': entries.map((row) => Map<String, Object?>.of(row)).toList(),
        'volumes': {
          for (final entry in volumes.entries)
            entry.key: entry.value is Map
                ? Map<String, Object?>.from(entry.value as Map) : entry.value,
        },
        'complete': snapshot['complete'],
      };
    } finally {
      if (identical(_phoneIndexInFlight[scope], current)) {
        _phoneIndexInFlight.remove(scope);
      }
    }
  }

  Future<Map<String, Object?>> _readPhonePdfIndex() async {
    final value = await _channel.invokeMapMethod<String, dynamic>('queryPhonePdfIndex');
    if (value == null) {
      throw StateError('Android did not return a valid MediaStore PDF index.');
    }
    final normalized = normalizePhonePdfIndexResponse(value);
    final entries = normalized['entries'] as List<Map<String, Object?>>;
    final volumes = normalized['volumes'] as Map<String, Object?>;
    return Map<String, Object?>.unmodifiable({
      'entries': List<Map<String, Object?>>.unmodifiable(
          entries.map((row) => UnmodifiableMapView<String, Object?>(row))),
      'volumes': Map<String, Object?>.unmodifiable({
        for (final entry in volumes.entries)
          entry.key: entry.value is Map
              ? Map<String, Object?>.unmodifiable(
                  Map<String, Object?>.from(entry.value as Map))
              : entry.value,
      }),
      'complete': normalized['complete'],
    });
  }

  /// Query only precisely identified, permission-authorized MediaStore rows.
  /// The caller must use the existing full scan if complete is false.
  Future<Map<String, Object?>> queryPhonePdfChanges({
    required List<String> mediaUris,
    required List<String> paths,
  }) async {
    if (!_isAndroid) {
      throw UnsupportedError('Android-only incremental Phone PDF query.');
    }
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'queryPhonePdfChanges', {
        'mediaUris': mediaUris,
        'paths': paths,
      },
    );
    if (raw == null || raw['complete'] != true) {
      return const {'complete': false};
    }
    final normalized = normalizePhonePdfIndexResponse(raw);
    return {
      'complete': true,
      'entries': normalized['entries'],
      'touchedMediaUris': (raw['touchedUris'] as List?)
              ?.whereType<String>().toList(growable: false) ?? <String>[],
      'touchedLocalPaths': (raw['touchedPaths'] as List?)
              ?.whereType<String>().toList(growable: false) ?? <String>[],
      'volumes': normalized['volumes'],
      'mountedVolumes': (raw['mountedVolumes'] as List?)
              ?.whereType<String>().toList(growable: false) ?? <String>[],
    };
  }

  /// Removes the synthetic root labels added by the Phone storage browser.
  /// The result is a true path relative to the storage volume.
  static String normalizePhoneFolderPath(String? value) {
    final segments = (value ?? '')
        .replaceAll('\\', '/')
        .split('/')
        .map((segment) => segment.trim())
        .where((segment) => segment.isNotEmpty)
        .toList();
    if (segments.isEmpty) return '';
    final first = segments.first.toLowerCase();
    if (first == 'internal' ||
        first == 'internal storage' ||
        first.startsWith('external storage ') ||
        first.startsWith('granted folder ')) {
      segments.removeAt(0);
    }
    return segments.join('/');
  }

  @visibleForTesting
  static bool isAndroidTrashPath(String? value) {
    if (value == null || value.trim().isEmpty) return false;
    final normalized = value.replaceAll('\\', '/').toLowerCase();
    final segments = normalized.split('/').where((part) => part.isNotEmpty);
    return segments.any((part) =>
        part == '.trash' ||
        part == '.trashed' ||
        part == '.recycle' ||
        part == 'recycle_bin' ||
        part == 'recycle bin');
  }

  /// The default top-level shared Grid root is protected even when a Phone
  /// Move is initiated through another picker or a stale SAF shortcut.
  static bool isDirectInternalGridRootUri(String? value) {
    if (value == null || value.isEmpty) return false;
    String decoded;
    try { decoded = Uri.decodeComponent(value); } catch (_) { decoded = value; }
    final normalized = decoded.replaceAll('\\', '/').toLowerCase();
    return RegExp(
        r'(?:/storage/emulated/0/|/storage/self/primary/|(?:^|/)primary:)docsgrid(?:/|$)')
        .hasMatch(normalized);
  }

  /// Reject known managed Roots and system Trash before any PDF source may be
  /// removed. Custom user-chosen Grid roots are also checked dynamically.
  static bool isRestrictedPhoneMoveDestination(String? uri) =>
      isCanonicalPortableRootUri(uri) ||
      isLegacyDocsGridStorageLocation(uri) ||
      isDirectInternalGridRootUri(uri) ||
      isAndroidTrashPath(uri);

  /// Normalizes the native MediaStore response separately from the Android
  /// channel guard, so the response contract can be unit-tested on every host.
  @visibleForTesting
  static Map<String, Object?> normalizePhonePdfIndexResponse(
    Map<String, dynamic> value,
  ) {
    if (value['entries'] is! List) {
      throw StateError('Android did not return a valid MediaStore PDF index.');
    }
    final entries = (value['entries'] as List)
        .whereType<Map>()
        .map((entry) => Map<String, Object?>.from(entry))
        .where((entry) => !isAndroidTrashPath(
          entry['folderPath'] as String? ?? entry['path'] as String?,
        ))
        .toList(growable: false);
    final volumes = value['volumes'] is Map
        ? Map<String, Object?>.from(value['volumes'] as Map)
        : <String, Object?>{};
    return {
      'entries': entries,
      'volumes': volumes,
      'complete': value['complete'] == true,
    };
  }

  /// ZIP restore stages PDF bytes with dart:io, unlike ordinary SAF imports.
  /// Resolve the selected *existing* local folders without changing the
  /// application's storage preference or silently choosing another library.
  Future<Map<String, String>> zipRestoreFileLocations() async {
    if (!_isAndroid) return const <String, String>{};
    final granted = await hasAllFilesAccess();
    final configured = await portableDataLocationsIfAvailable();
    final documents = configured['documentsUri'];
    final library = configured['libraryUri'];
    Map<String, String>? mapped;
    if (granted &&
        ((documents?.startsWith('content://') ?? false) ||
         (library?.startsWith('content://') ?? false))) {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'resolveZipRestoreFileLocations', {
          'documentsUri': documents,
          'libraryUri': library,
        },
      );
      if (raw != null) {
        mapped = <String, String>{
          if (raw['documentsUri'] is String)
            'documentsUri': raw['documentsUri'] as String,
          if (raw['libraryUri'] is String)
            'libraryUri': raw['libraryUri'] as String,
        };
      }
    }
    return validateZipRestoreFileLocations(
      configured: configured,
      allFilesAccess: granted,
      localEquivalent: mapped,
    );
  }

  /// Pure, fail-closed preflight contract, independently testable on Linux/iOS.
  /// A URI from an unknown provider must NEVER be converted to an assumed
  /// device path; this would restore into a different and possibly empty tree.
  @visibleForTesting
  static Map<String, String> validateZipRestoreFileLocations({
    required Map<String, String> configured,
    required bool allFilesAccess,
    Map<String, String>? localEquivalent,
  }) {
    if (!allFilesAccess) {
      throw StateError(
        'Full internal storage access is currently disabled for DocsGrid. '
        'Enable it in Android Settings before restoring a ZIP. '
        'No existing PDFs or database records were changed.',
      );
    }
    final documents = configured['documentsUri'];
    final library = configured['libraryUri'];
    if (documents == null || library == null ||
        documents.isEmpty || library.isEmpty) {
      throw StateError(
        'DocsGrid restore destinations are not initialized. '
        'Open Storage settings to verify your existing DocsGrid folders. '
        'No existing PDFs or database records were changed.',
      );
    }
    final docsFile = documents.startsWith('file://')
        ? documents : localEquivalent?['documentsUri'];
    final libraryFile = library.startsWith('file://')
        ? library : localEquivalent?['libraryUri'];

    bool validFileUri(String? value) {
      if (value == null || !value.startsWith('file://')) return false;
      try {
        final uri = Uri.parse(value);
        final path = uri.toFilePath();
        return uri.scheme == 'file' && uri.host.isEmpty &&
            uri.query.isEmpty && uri.fragment.isEmpty &&
            path.startsWith('/') && path != '/' &&
            !path.split('/').contains('..');
      } catch (_) {
        return false;
      }
    }
    if (!validFileUri(docsFile) || !validFileUri(libraryFile)) {
      throw StateError(
        'Full internal storage access is allowed, but the selected DocsGrid '
        'folders are not available as writable local file destinations. '
        'A cloud, SD-card or unavailable document-provider folder cannot be '
        'silently replaced with another library. Check the selected storage '
        'location before retrying. No PDF or database was changed.',
      );
    }
    if (Uri.parse(docsFile!).toFilePath() ==
        Uri.parse(libraryFile!).toFilePath()) {
      throw StateError(
        'DocsGrid cannot restore PDFs when the selected Documents and '
        'Folders destinations are the same directory. '
        'No PDF or database was changed.',
      );
    }
    return {
      'documentsUri': docsFile,
      'libraryUri': libraryFile,
    };
  }

  Future<bool> hasAllFilesAccess() async {
    if (!_isAndroid) return false;
    return await _channel.invokeMethod<bool>('hasAllFilesAccess') ?? false;
  }

  /// Actual primary shared-storage occupancy reported by Android StatFs.
  Future<Map<String, int>> phoneStorageUsage() async {
    final value = await _channel.invokeMapMethod<String, dynamic>('getStorageUsage');
    if (value == null || value['usedBytes'] is! num ||
        value['totalBytes'] is! num || value['availableBytes'] is! num) {
      throw StateError('Android did not return valid phone storage usage.');
    }
    return {
      'usedBytes': (value['usedBytes'] as num).toInt(),
      'totalBytes': (value['totalBytes'] as num).toInt(),
      'availableBytes': (value['availableBytes'] as num).toInt(),
    };
  }

  /// Returns an empty map when Android's optional all-files permission is not granted.
  /// This lets ordinary imports and folder operations retain their SAF/private fallback.
  /// Other platform/storage errors still propagate and are not silently hidden.
  /// iOS local archive paths are separate from the selected Files library.
  static Future<Map<String, String>> iosPrivateArchiveLocations() async {
    final documents = await getApplicationDocumentsDirectory();
    final support = await getApplicationSupportDirectory();
    final root = p.join(documents.path, 'DocsGrid');
    final backups = p.join(root, 'Backups');
    final recovery = p.join(support.path, 'docsgrid', 'recovery');
    return {
      'rootUri': Uri.directory(root).toString(),
      'backupsUri': Uri.directory(backups).toString(),
      'fullBackupsUri': Uri.directory(p.join(backups, 'Full')).toString(),
      'databaseBackupsUri': Uri.directory(p.join(backups, 'Database')).toString(),
      'recoveryUri': Uri.directory(recovery).toString(),
    };
  }

  Future<Map<String, String>> portableDataLocationsIfAvailable() async {
    if (_isIOS && await selectedFolder() == null) {
      return const <String, String>{};
    }
    if (_isAndroid && !await hasAllFilesAccess()) {
      // A previously selected SAF recovery tree is valid without all-files
      // access. Only fall back when the native layer reports that no
      // accessible portable tree exists because the special permission is off.
      try {
        return await portableDataLocations();
      } on PlatformException catch (error) {
        if (error.code == 'STORAGE_ERROR' &&
            (error.message ?? '').contains('Allow Full internal storage access')) {
          return const <String, String>{};
        }
        rethrow;
      }
    }
    return portableDataLocations();
  }

  /// Opens Android's special app-specific all-files access settings page.
  /// The user must explicitly enable the switch and return to DocsGrid.
  Future<bool> requestAllFilesAccess() async {
    if (!_isAndroid) {
      throw UnsupportedError('All-files access is available only on Android.');
    }
    return await _channel.invokeMethod<bool>('requestAllFilesAccess') ?? false;
  }

  Future<Map<String, String>?> selectedFolder() async {
    if (!_isAndroid && !_isIOS) return null;
    final value = await _channel.invokeMapMethod<String, dynamic>('getSelectedFolder');
    if (value == null || value['uri'] == null) return null;
    return {'uri': value['uri'] as String, 'name': (value['name'] as String?) ?? 'Selected folder'};
  }

  /// OS-exposed shared storage and all persisted SAF read grants. No picker.
  @visibleForTesting
  static List<Map<String, String>> normalizeAccessibleStorageRoots(
    Iterable<dynamic> values,
  ) {
    final roots = <Map<String, String>>[];
    final seen = <String>{};
    for (final value in values) {
      if (value is! Map) continue;
      final uri = value['uri'], name = value['name'];
      if (uri is! String || uri.isEmpty || !seen.add(uri)) continue;
      roots.add({'uri': uri, 'name': name is String && name.isNotEmpty ? name : 'Granted folder'});
    }
    return roots;
  }

  Future<List<Map<String, String>>> accessibleStorageRoots() async {
    if (!_isAndroid && !_isIOS) return const [];
    final values = await _channel.invokeListMethod<dynamic>('getAccessibleScanRoots') ?? const [];
    return normalizeAccessibleStorageRoots(values);
  }

  /// iOS can browse a user-authorized Files folder separately from the Grid
  /// storage destination. Android uses its existing storage roots.
  Future<Map<String, String>?> choosePhoneFolder() async {
    if (!_isIOS) return null;
    final selected =
        await _channel.invokeMapMethod<String, dynamic>('choosePhoneFolder');
    if (selected == null || selected['uri'] is! String) return null;
    return {
      'uri': selected['uri'] as String,
      'name': selected['name'] as String? ?? 'Files',
    };
  }

  /// Resolve the actual managed Grid root, never the generic internal drive.
  Future<GridStorageBoundary> gridStorageBoundary() async {
    try {
      final current = await portableDataLocationsIfAvailable();
      return GridStorageBoundary(activeRootUri: current['rootUri']);
    } catch (_) {
      try {
        final cached = await cachedPortableDataLocations();
        if (cached['rootUri'] != null) {
          return GridStorageBoundary(activeRootUri: cached['rootUri']);
        }
        if (_isIOS) {
          // With no Apple Files Grid root the app-private PDF folder is
          // excluded instead; no storage or database mutation occurs.
          final base = await getApplicationDocumentsDirectory();
          return GridStorageBoundary(activeRootUri:
              Uri.file(p.join(base.path, 'DocsGrid', 'PDFs')).toString());
        }
      } catch (_) {
        // Missing optional platform storage/preferences during a Phone action
        // must not block the existing safety checks for known Grid roots.
      }
      return GridStorageBoundary();
    }
  }

  /// Checks whether the OS still grants access to the saved external folder.
  /// This does not modify the selected folder or any document record.
  Future<Map<String, String>> checkStorageAccess() async {
    if (!_isAndroid && !_isIOS) {
      return normalizeAccessStatus({
        'status': 'unsupported',
        'message': 'External folder storage is unavailable on this platform.',
      });
    }
    final value = await _channel.invokeMapMethod<String, dynamic>('checkStorageAccess');
    return normalizeAccessStatus(value);
  }

  Future<Map<String, String>?> chooseFolder() async {
    if (!_isAndroid && !_isIOS) {
      throw UnsupportedError('Choosing a storage folder is not supported on this device.');
    }
    final value = await _channel.invokeMapMethod<String, dynamic>('chooseFolder');
    if (value == null || value['uri'] == null) return null;
    return {'uri': value['uri'] as String, 'name': (value['name'] as String?) ?? 'Selected folder'};
  }

  /// Selects an existing DocsGrid backup tree without creating missing folders.
  /// Android validates Documents/Folders/Database/Recovery and at least one
  /// snapshot before updating the active portable-storage preferences.
  /// Select any readable PDF folder for recovery without changing the
  /// application's managed storage root or creating a destination folder.
  /// User-approved external SAF destination. Does not change Grid storage.
  Future<Map<String, String>?> chooseIosRecoveryDestination() async {
    if (!_isIOS) return null;
    final result = await _channel.invokeMapMethod<String, dynamic>('chooseIosRecoveryDestination');
    if (result == null || result['uri'] is! String) return null;
    return {'uri': result['uri'] as String, 'name': result['name'] as String? ?? 'Files'};
  }

  Future<Map<String, String>?> iosRecoveryDestination() async {
    if (!_isIOS) return null;
    final result = await _channel.invokeMapMethod<String, dynamic>('getIosRecoveryDestination');
    if (result == null || result['uri'] is! String) return null;
    return {'uri': result['uri'] as String, 'name': result['name'] as String? ?? 'Files'};
  }

  Future<void> clearIosRecoveryDestination() async {
    if (!_isIOS) return;
    await _channel.invokeMethod<bool>('clearIosRecoveryDestination');
  }

  Future<Map<String, String>?> chooseBackupExportFolder() async {
    if (!_isAndroid && !_isIOS) {
      throw UnsupportedError('Backup export picker is unavailable on this platform.');
    }
    final result = await _channel.invokeMapMethod<String, dynamic>(
        'chooseBackupExportFolder');
    if (result == null || result['uri'] is! String) return null;
    return {
      'uri': result['uri'] as String,
      'name': result['name'] is String
          ? result['name'] as String : 'Selected export folder',
    };
  }

  /// Read-only selection of an exported A001 folder; no active-root changes.
  Future<Map<String, String>?> chooseBackupChainFolder() async {
    if (!_isAndroid && !_isIOS) {
      throw UnsupportedError('Backup series folder picker is unavailable on this platform.');
    }
    final result = await _channel.invokeMapMethod<String, dynamic>(
        'chooseBackupChainFolder');
    if (result == null || result['uri'] is! String) return null;
    return {'uri': result['uri'] as String, 'name': 'Selected backup series'};
  }

  Future<Map<String, String>?> choosePdfRecoveryFolder() async {
    if (!_isAndroid && !_isIOS) {
      throw UnsupportedError('PDF folder recovery is unavailable on this platform.');
    }
    final result = await _channel.invokeMapMethod<String, dynamic>(
        'choosePdfRecoveryFolder');
    if (result == null || result['uri'] is! String) return null;
    return {
      'uri': result['uri'] as String,
      'name': result['name'] is String
          ? result['name'] as String : 'Selected PDF folder',
    };
  }

  @visibleForTesting
  static Map<String, String>? normalizeRecoverySource(
      Map<String, dynamic>? value) {
    if (value == null || value['uri'] is! String) return null;
    // Only accept actual validated storage URIs from the native read-only
    // selector. Never replace active DocsGrid storage preferences.
    final root = value['uri'] as String;
    if (!root.startsWith('content://') && !root.startsWith('file://')) {
      return null;
    }
    final result = <String, String>{
      'uri': root,
      'name': value['name'] is String ? value['name'] as String : 'DocsGrid',
    };
    for (final key in [
      'rootUri', 'databaseUri', 'documentsUri', 'libraryUri', 'recoveryUri',
      'backupsUri', 'fullBackupsUri', 'databaseBackupsUri',
    ]) {
      final uri = value[key];
      if (uri is String &&
          (uri.startsWith('content://') || uri.startsWith('file://'))) {
        result[key] = uri;
      }
    }
    // Read-only metadata recovery must have an actual source DB location.
    if (result['databaseUri'] == null ||
        result['documentsUri'] == null ||
        result['libraryUri'] == null) {
      throw StateError('Selected old DocsGrid source has no usable PDF/database paths.');
    }
    return result;
  }

  Future<Map<String, String>?> chooseRecoveryFolder() async {
    if (!_isAndroid) {
      throw UnsupportedError('Selecting an existing portable recovery tree is currently supported on Android only. Existing data has not been changed.');
    }
    final value = await _channel.invokeMapMethod<String, dynamic>('chooseRecoveryFolder');
    return normalizeRecoverySource(value);
  }

  Future<String> savePdf({
    required String treeUri,
    required String name,
    required Uint8List bytes,
  }) async {
    final uri = await _channel.invokeMethod<String>('savePdf', {
      'treeUri': treeUri,
      'name': name,
      'bytes': bytes,
    });
    if (uri == null) throw StateError('The platform did not return the saved PDF location.');
    return uri;
  }

  Future<String> createDirectory({required String parentUri, required String name}) async {
    final result = await _channel.invokeMethod<String>('createDirectory', {
      'parentUri': parentUri,
      'name': name,
    });
    if (result == null) throw StateError('The platform did not return the created folder location.');
    return result;
  }

  Future<String> copyPdf({
    required String sourceUri,
    required String parentUri,
    required String name,
    int? originalLastModifiedMillis,
  }) async {
    // Older restored folder records may still contain a bare absolute
    // filesystem path instead of a URI. Normalize at the storage boundary so
    // every PDF-import caller (Grid folder import, WhatsApp share, scanner,
    // move/copy) sends a valid file:// URI to Android.
    final normalizedParentUri = _isAndroid && parentUri.startsWith('/')
        ? Uri.file(parentUri).toString()
        : parentUri;
    final result = await _channel.invokeMethod<String>('copyPdf', {
      'sourceUri': sourceUri,
      'parentUri': normalizedParentUri,
      'name': name,
      if (originalLastModifiedMillis != null && originalLastModifiedMillis > 0)
        'originalLastModifiedMillis': originalLastModifiedMillis,
    });
    if (result == null) throw StateError('The platform did not return the copied PDF location.');
    return result;
  }

  Future<void> copyPdfToPath({required String sourceUri, required String destinationPath}) async {
    final copied = await _channel.invokeMethod<bool>('copyPdfToPath', {
      'sourceUri': sourceUri,
      'destinationPath': destinationPath,
    });
    if (copied != true) throw StateError('The platform could not copy the PDF into app storage.');
  }

  Future<void> verifyPdfBeforeRemoval(String uri, String? expected) async {
    if (expected == null || !RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(expected)) {
      throw StateError('Missing verified PDF checksum. The file was kept.');
    }
    final actual = uri.startsWith('content://') || uri.startsWith('file://')
        ? await sha256Pdf(uri)
        : (await sha256.bind(File(uri).openRead()).first).toString();
    if (actual.toLowerCase() != expected.toLowerCase()) {
      throw StateError('The PDF has changed. The current file was kept.');
    }
  }

  Future<String> sha256Pdf(String uri) async {
    final result = await _channel.invokeMethod<String>('sha256Pdf', {'uri': uri});
    if (result == null) throw StateError('The platform did not return a PDF checksum.');
    return result;
  }

  Future<Uint8List> readPdf(String uri) async {
    final result = await _channel.invokeMethod<Uint8List>('readPdf', {'uri': uri});
    if (result == null) throw StateError('The platform did not return PDF bytes.');
    return result;
  }

  Future<String> findChildUri({required String parentUri, required String name}) async {
    final result = await _channel.invokeMethod<String>('findChildUri', {
      'parentUri': parentUri,
      'name': name,
    });
    if (result == null) throw StateError('The platform could not resolve a child storage location.');
    return result;
  }

  Future<String> renamePdf({required String uri, required String name}) async {
    final result = await _channel.invokeMethod<String>('renamePdf', {'uri': uri, 'name': name});
    if (result == null) throw StateError('The platform did not return the renamed PDF location.');
    return result;
  }

  /// Identity, not content equality. An identical SHA-256 alone cannot prove
  /// that deleting one URI leaves a second physical PDF untouched.
  /// Unknown or unsupported provider identity fails closed (throws).
  Future<bool> samePhysicalPdf({
    required String sourceUri,
    required String otherUri,
  }) async {
    if (sourceUri == otherUri) return true;
    String? localPath(String uri) {
      if (uri.startsWith('/')) return p.normalize(uri);
      final parsed = Uri.tryParse(uri);
      return parsed?.scheme == 'file' ? p.normalize(parsed!.toFilePath()) : null;
    }
    final first = localPath(sourceUri);
    final second = localPath(otherUri);
    if (first != null && first == second) return true;
    final value = await _channel.invokeMethod<bool>('samePhysicalPdf', {
      'sourceUri': sourceUri,
      'otherUri': otherUri,
    });
    if (value == null) {
      throw StateError('Android could not establish whether the Phone and Grid PDFs are independent.');
    }
    return value;
  }

  Future<void> deletePdf(String uri) async {
    final deleted = await _channel.invokeMethod<bool>('deletePdf', {'uri': uri});
    if (deleted != true) throw StateError('The platform could not delete the PDF.');
  }

  /// Opens Grid PDFs through the Android app chooser. An SAF URI often cannot
  /// be re-granted directly to a third-party reader, so stage verified bytes
  /// once through the existing native streaming copy and share only that copy.
  /// Phone PDFs keep their original opening behaviour.
  Future<void> openPdf(String uri, {bool gridPdf = false}) async {
    if (gridPdf && _isAndroid) {
      final kind = gridPdfReferenceKind(uri);
      if (kind == GridPdfReferenceKind.missingFile) {
        throw StateError(
          'The PDF file is unavailable (metadata only). '
          'Use PDF options > Relink PDF to select a verified copy. '
          'The library record has been preserved.',
        );
      }
      if (kind == GridPdfReferenceKind.unsupported) {
        throw StateError(
          'Grid PDF has an unsupported storage location. '
          'Use PDF options > Relink PDF to select a verified copy.',
        );
      }
      final normalizedUri = uri.startsWith('/')
          ? Uri.file(uri).toString()
          : uri;
      final cache = Directory(p.join(
        (await getTemporaryDirectory()).path,
        'docsgrid_grid_pdf',
      ));
      await cache.create(recursive: true);
      await _pruneGridPdfOpenCache(cache);
      final staged = File(p.join(
        cache.path,
        'grid_${DateTime.now().microsecondsSinceEpoch}.pdf',
      ));
      try {
        await copyPdfToPath(
          sourceUri: normalizedUri,
          destinationPath: staged.path,
        );
        final opened = await _channel.invokeMethod<bool>('openPdf', {
          'uri': staged.uri.toString(),
          'gridPdf': true,
        });
        if (opened != true) {
          throw StateError('Android could not launch the PDF app chooser.');
        }
      } catch (_) {
        try {
          if (await staged.exists()) await staged.delete();
        } catch (_) {
          // Failure to clean up a temporary file must not mask the error.
        }
        rethrow;
      }
      // Do NOT delete the staged file on chooser dismissal or app resume:
      // the receiving PDF app may still be reading its granted content URI.
      return;
    }
    if (gridPdf && uri.startsWith('/')) {
      final opened = await _channel.invokeMethod<bool>('openPdf', {
        'uri': Uri.file(uri).toString(),
      });
      if (opened != true) throw StateError('Could not open the Grid PDF.');
      return;
    }
    if (uri.startsWith('file://')) {
      if (gridPdf) {
        final opened = await _channel.invokeMethod<bool>('openPdf', {'uri': uri});
        if (opened != true) throw StateError('Could not open the Grid PDF.');
        return;
      }
      final result = await OpenFilex.open(
        Uri.parse(uri).toFilePath(),
        type: 'application/pdf',
      );
      if (result.type != ResultType.done) {
        throw StateError(result.message.isEmpty
            ? 'No PDF viewer is available.'
            : result.message);
      }
      return;
    }
    final opened = await _channel.invokeMethod<bool>('openPdf', {'uri': uri});
    if (opened != true) throw StateError('Could not open the PDF.');
  }

  /// Limit retained chooser copies without revoking access from a reader
  /// that is still opening asynchronously. Only files owned by this feature
  /// are eligible; active/young copies are never deleted.
  Future<void> _pruneGridPdfOpenCache(Directory cache) async {
    try {
      final files = await cache.list(followLinks: false)
          .where((entry) => entry is File &&
              p.basename(entry.path).startsWith('grid_') &&
              p.extension(entry.path).toLowerCase() == '.pdf')
          .cast<File>()
          .toList();
      files.sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
      final now = DateTime.now();
      for (var i = 0; i < files.length; i++) {
        final age = now.difference(await files[i].lastModified());
        // Keep at most 20 long-lived copies. Never delete an open copy
        // less than two hours old; all copies expire after 72 hours.
        if (age > const Duration(hours: 72) ||
            (i >= 20 && age > const Duration(hours: 2))) {
          await files[i].delete();
        }
      }
    } catch (_) {
      // Cache housekeeping must never prevent the user from opening a PDF.
    }
  }

  /// Writes a generic UTF-8 metadata file through the platform's granted
  /// folder handle. This intentionally does not use PDF-only storage APIs.
  /// Publishes a private staged file into a user-selected shared folder.
  /// Android streams and SHA-256 verifies the copy before the final name appears.
  /// Read authoritative source mtime before archiving a Phone PDF.
  /// A provider that does not expose this metadata returns null.
  Future<int?> phonePdfLastModifiedMillis(String uri) async {
    if (!_isAndroid) return null;
    final value = await _channel.invokeMethod<int>('phonePdfLastModifiedMillis', {
      'uri': uri,
    });
    return value != null && value > 0 ? value : null;
  }

  /// Presentation-only stamp. Null means no stable, readable revision.
  Future<String?> thumbnailSourceRevision(String uri) async {
    final revision = await _channel.invokeMethod<String>('thumbnailSourceRevision', {
      'uri': uri,
    });
    return revision != null && revision.startsWith('v1:') ? revision : null;
  }

  Future<String> copyFileToStorage({
    required String sourcePath,
    required String parentUri,
    required String name,
    String mimeType = 'application/octet-stream',
    int? originalLastModifiedMillis,
  }) async {
    final result = await _channel.invokeMethod<String>('copyFileToStorage', {
      'sourcePath': sourcePath,
      'parentUri': parentUri,
      'name': name,
      'mimeType': mimeType,
      if (originalLastModifiedMillis != null && originalLastModifiedMillis > 0)
        'originalLastModifiedMillis': originalLastModifiedMillis,
    });
    if (result == null) {
      throw StateError('The platform did not return the published file location.');
    }
    return result;
  }

  /// Stages a selected provider file into app-private storage and verifies
  /// its digest before Dart can parse or restore it.
  Future<void> copyStorageFileToPath({
    required String sourceUri,
    required String destinationPath,
  }) async {
    final copied = await _channel.invokeMethod<bool>('copyStorageFileToPath', {
      'sourceUri': sourceUri,
      'destinationPath': destinationPath,
    });
    if (copied != true) {
      throw StateError('The selected storage file could not be staged safely.');
    }
  }

  Future<String> writeTextFile({
    required String parentUri,
    required String name,
    required String contents,
  }) async {
    final result = await _channel.invokeMethod<String>('writeTextFile', {
      'parentUri': parentUri,
      'name': name,
      'contents': contents,
    });
    if (result == null) throw StateError('The platform did not return the metadata file location.');
    return result;
  }

  Future<String> readTextFile(String uri) async {
    final result = await _channel.invokeMethod<String>('readTextFile', {'uri': uri});
    if (result == null) throw StateError('The platform did not return metadata contents.');
    return result;
  }

  /// Recursively discovers PDFs only inside the root the user explicitly
  /// granted through SAF / Files. URIs stay opaque; no guessed filesystem path
  /// or unrestricted device-wide storage scan is attempted.
  Future<List<Map<String, Object?>>> listPdfFilesRecursively(
    String rootUri, {
    int maxEntries = 50000,
    int maxDepth = 64,
    bool includeEmptyFolders = false,
    void Function(String relativePath)? onFolder,
  }) async {
    final pending = <({String uri, String path, int depth})>[
      (uri: rootUri, path: '', depth: 0),
    ];
    final visited = <String>{};
    final pdfs = <Map<String, Object?>>[];
    var visitedEntries = 0;
    while (pending.isNotEmpty) {
      final current = pending.removeLast();
      if (!visited.add(current.uri)) continue;
      if (current.depth > maxDepth) {
        throw StateError('The selected folder is nested too deeply to index safely.');
      }
      final children = await listDirectory(current.uri);
      if (current.path.isNotEmpty) onFolder?.call(current.path);
      for (final child in children) {
        visitedEntries++;
        if (visitedEntries > maxEntries) {
          throw StateError('The selected folder contains more than $maxEntries entries. Choose a smaller folder.');
        }
        final name = child['name'] as String;
        final uri = child['uri'] as String;
        if (child['isDirectory'] == true) {
          final path = current.path.isEmpty ? name : '${current.path}/$name';
          if (isExcludedStorageDirectoryPath(path)) continue;
          pending.add((
            uri: uri,
            path: path,
            depth: current.depth + 1,
          ));
        } else if (name.toLowerCase().endsWith('.pdf')) {
          pdfs.add(<String, Object?>{
            'name': name,
            'uri': uri,
            'folderPath': current.path,
            'parentUri': current.uri,
            'sizeBytes': (child['size'] as num?)?.toInt() ?? 0,
          });
        }
      }
    }
    pdfs.sort((a, b) {
      final folder = (a['folderPath'] as String).compareTo(b['folderPath'] as String);
      return folder != 0 ? folder : (a['name'] as String).toLowerCase()
          .compareTo((b['name'] as String).toLowerCase());
    });
    return pdfs;
  }


  /// System trash folders are not part of the user's document library.
  /// Android vendors (including Samsung My Files) expose these as hidden
  /// ".Trash" directories; never recurse into them or surface their PDFs.
  /// Shared production filter for phone directory discovery.
  static bool isExcludedStorageDirectoryPath(String path) =>
      isAndroidTrashPath(path);

  /// Lists PDFs and only folders that contain PDFs somewhere below them,
  /// within the explicitly granted SAF root. Empty folder branches are omitted.
  Future<List<Map<String, Object?>>> listStorageTreeRecursively(
    String rootUri, {int maxEntries = 50000, int maxDepth = 64,
    bool includeEmptyFolders = false, String rootLabel = '',
    GridStorageBoundary? excludeGrid}) async {
    final pending = <({String uri, String path, int depth})>[
      (uri: rootUri, path: '', depth: 0),
    ];
    final visited = <String>{};
    final entries = <Map<String, Object?>>[];
    final counts = <String, int>{}, sizes = <String, int>{}, unknownSizes = <String, int>{};
    final withPdfs = <String>{}, allFolders = <String>{}, inaccessible = <String>[];
    final incompleteFolders = <String>{};
    var visitedEntries = 0;

    // SAF providers can be slow. Read a bounded batch of directories in
    // parallel instead of making one platform-channel round trip at a time.
    const scanConcurrency = 4;
    while (pending.isNotEmpty) {
      final batch = <({String uri, String path, int depth})>[];
      while (pending.isNotEmpty && batch.length < scanConcurrency) {
        final current = pending.removeLast();
        if (visited.add(current.uri)) {
          if (current.depth > maxDepth) {
            throw StateError('Storage is nested too deeply to scan safely.');
          }
          batch.add(current);
        }
      }
      if (batch.isEmpty) continue;

      final readErrors = <String, Object>{};
      final childLists = await Future.wait(batch.map((current) async {
        try {
          return await listDirectory(current.uri);
        } catch (error) {
          readErrors[current.uri] = error;
          return null;
        }
      }));

      for (var batchIndex = 0; batchIndex < batch.length; batchIndex++) {
        final current = batch[batchIndex];
        final children = childLists[batchIndex];
        if (children == null) {
          final error = readErrors[current.uri]!;
          if (current.depth == 0) throw error;
          inaccessible.add(current.path);
          var incompletePath = current.path;
          while (incompletePath.isNotEmpty) {
            incompleteFolders.add(incompletePath);
            final slash = incompletePath.lastIndexOf('/');
            incompletePath = slash < 0 ? '' : incompletePath.substring(0, slash);
          }
          entries.add({
            'name': current.path.split('/').last,
            'uri': current.uri,
            'folderPath': current.path.contains('/')
                ? current.path.substring(0, current.path.lastIndexOf('/'))
                : '',
            'path': current.path,
            'isDirectory': true,
            'isInaccessible': true,
            'accessError': error.toString(),
          });
          continue;
        }

        for (final child in children) {
          if (++visitedEntries > maxEntries) {
            throw StateError('Storage exceeds $maxEntries entries; scan stopped safely.');
          }
          final name = child['name'] as String;
          final uri = child['uri'] as String;
          if (child['isDirectory'] == true) {
            final path = current.path.isEmpty ? name : '${current.path}/$name';
            if (isExcludedStorageDirectoryPath(path) ||
                (excludeGrid?.isManagedPath(path,
                    scanRootUri: rootUri, rootLabel: rootLabel) ?? false)) {
              continue;
            }
            allFolders.add(path);
            pending.add((uri: uri, path: path, depth: current.depth + 1));
          } else if (name.toLowerCase().endsWith('.pdf')) {
            if (excludeGrid?.isManagedPath(current.path,
                scanRootUri: rootUri, rootLabel: rootLabel) ?? false) {
              continue;
            }
            final size = (child['sizeBytes'] as num?)?.toInt() ??
                (child['size'] as num?)?.toInt() ?? 0;
            final sizeKnown = child['sizeKnown'] as bool? ?? true;
            entries.add({
              'name': name,
              'uri': uri,
              'folderPath': current.path,
              'sizeBytes': size < 0 ? 0 : size,
              'sizeKnown': sizeKnown,
              'lastModified': child['lastModified'],
              'isDirectory': false,
            });
            // Only mark the folder that directly contains this PDF.
            if (current.path.isNotEmpty) {
              withPdfs.add(current.path);
              counts[current.path] = (counts[current.path] ?? 0) + 1;
              sizes[current.path] = (sizes[current.path] ?? 0) + (size < 0 ? 0 : size);
              if (!sizeKnown) {
                unknownSizes[current.path] = (unknownSizes[current.path] ?? 0) + 1;
              }
            }
          }
        }
      }
    }
    final folders = includeEmptyFolders ? allFolders : withPdfs;
    entries.addAll(folders.map((path) {
      final parts = path.split('/');
      return <String,Object?>{'name':parts.last,'uri':'',
        'folderPath':parts.length == 1 ? '' : parts.sublist(0,parts.length-1).join('/'),
        'path':path,'isDirectory':true,'pdfCount':counts[path] ?? 0,'sizeBytes':sizes[path] ?? 0,
        'isIncomplete':incompleteFolders.contains(path),
        'unknownSizeCount':unknownSizes[path] ?? 0,
        'isSizeIncomplete':(unknownSizes[path] ?? 0) > 0 || incompleteFolders.contains(path)};
    }));
    entries.sort((a,b) {
      final pth=(a['folderPath'] as String).compareTo(b['folderPath'] as String);
      if(pth!=0)return pth;
      if(a['isDirectory']!=b['isDirectory'])return a['isDirectory']==true?-1:1;
      return (a['name'] as String).toLowerCase().compareTo((b['name'] as String).toLowerCase());
    });
    if(rootLabel.isNotEmpty) {
      var totalCount=0,totalBytes=0,totalUnknownSizes=0;
      for(final entry in entries) {
        if(entry['isDirectory']!=true) {
          final folder=entry['folderPath'] as String? ?? '';
          // The virtual Internal folder represents root-level PDFs only.
          if (folder.isEmpty) {
            totalCount++;
            totalBytes+=(entry['sizeBytes'] as num?)?.toInt() ?? 0;
            if (entry['sizeKnown'] == false) totalUnknownSizes++;
          }
          entry['folderPath']=folder.isEmpty?rootLabel:'$rootLabel/$folder';
        } else {
          final path=entry['path'] as String? ?? '';
          if(path.isNotEmpty) {
            entry['path']='$rootLabel/$path';
            entry['folderPath']=path.contains('/')?'$rootLabel/${path.substring(0,path.lastIndexOf('/'))}':rootLabel;
          }
        }
      }
      if (totalCount > 0) {
        entries.add({'name':rootLabel,'uri':rootUri,'folderPath':'','path':rootLabel,
          'isDirectory':true,'pdfCount':totalCount,'sizeBytes':totalBytes,
          'isIncomplete':inaccessible.isNotEmpty,
          'unknownSizeCount':totalUnknownSizes,
          'isSizeIncomplete':inaccessible.isNotEmpty || totalUnknownSizes > 0});
      }
    }
    if(inaccessible.isNotEmpty) {
      entries.add({'name':'${inaccessible.length} inaccessible folder(s)',
      'uri':'','folderPath':'','isDirectory':true,'isInaccessibleSummary':true,'inaccessibleCount':inaccessible.length});
    }
    return entries;
  }

  /// Enumerates only immediate children. Returned URIs remain opaque platform
  /// handles; callers must never convert them into filesystem paths.
  /// A local Android Grid directory can be checked without enumerating PDFs.
  /// SAF/iOS retain the existing provider validation and permission semantics.
  Future<void> verifyGridDirectory(String uri) async {
    if (_isAndroid && uri.startsWith('file://')) {
      final verified = await _channel.invokeMethod<bool>(
          'checkLocalGridDirectory', {'uri': uri});
      if (verified != true) throw StateError('Grid directory could not be verified.');
      return;
    }
    await listDirectory(uri);
  }

  Future<List<Map<String, Object?>>> listDirectory(String uri) async {
    final result = await _channel.invokeListMethod<dynamic>('listDirectory', {'uri': uri});
    if (result == null) throw StateError('The platform could not list the selected folder.');
    return result.map((entry) {
      if (entry is! Map) throw StateError('The platform returned an invalid directory entry.');
      final item = Map<String, Object?>.from(entry);
      if (item['name'] is! String || item['uri'] is! String || item['isDirectory'] is! bool) {
        throw StateError('The platform returned an incomplete directory entry.');
      }
      return item;
    }).toList(growable: false);
  }
}
