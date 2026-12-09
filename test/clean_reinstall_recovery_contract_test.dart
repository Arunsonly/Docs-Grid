import 'dart:io';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('clean reinstall uses permission-first recovery and resumes the source', () {
    final main = File('lib/main.dart').readAsStringSync();
    final screen = File('lib/features/tools/document_tools_screen.dart').readAsStringSync();
    final storageService = File('lib/core/storage/storage_location_service.dart').readAsStringSync();
    final native = File('platform/android/MainActivity.kt').readAsStringSync();
    final firstLaunch = main.substring(main.indexOf('Future<void> _offerRestoreOnFirstLaunch('),
        main.indexOf('if (Platform.isIOS) {', main.indexOf('Future<void> _offerRestoreOnFirstLaunch(')));
    final permission = firstLaunch.indexOf('await _requestFirstLaunchStoragePermission(storage)');
    final scan = firstLaunch.indexOf('await storage.discoverFirstLaunchStorage(retryFailed: true)');
    final fresh = firstLaunch.indexOf('if (oldSource == null)');
    final restore = firstLaunch.indexOf("title: const Text('Welcome Back!')");
    expect(permission, greaterThanOrEqualTo(0));
    expect(scan, greaterThan(permission));
    expect(fresh, greaterThan(scan));
    expect(restore, greaterThan(fresh));
    expect(firstLaunch, contains('if (!granted || !mounted) return;'));
    expect(firstLaunch, isNot(contains('Check for previous DocsGrid data')));
    expect(firstLaunch, contains("quickAction: 'restore_selected_portable'"));
    expect(main, contains('if (!_startupContentReady)'));
    final probe = storageService.substring(storageService.indexOf('Future<Map<String, String>?> _discoverOldDocsGridStorage('),
        storageService.indexOf('Future<Map<String, String>> cachedPortableDataLocations()'));
    expect(probe, contains("'getOldDocsGridRoots'"));
    expect(probe, isNot(contains('portableDataLocations')));
    final roots = native.substring(native.indexOf('"getOldDocsGridRoots" ->'),
        native.indexOf('"getDocsGridInstallTime" ->'));
    expect(roots, isNot(contains('mkdir')));
    expect(roots, isNot(contains('ensureDirectory')));
    expect(roots, contains('java.io.File(internal, "DocsGrid")'));
    final start = screen.indexOf('Future<void> _restorePortableSnapshot({');
    final verify = screen.indexOf('final snapshot = await _tools.verifyLatestPortableMetadataSnapshot', start);
    final preflight = screen.substring(start, verify);
    expect(preflight, contains('!await storage.hasAllFilesAccess()'));
    expect(preflight, contains('_resumeRecoverySource = selectedSource;'));
    expect(preflight, contains('await storage.requestAllFilesAccess();'));
    expect(screen, contains('selectedSource: source);'));
    expect(preflight, contains('await storage.discoverOldDocsGridStorage()'));
  });

  test('loose recovery preserves existing folder paths and never needs a ZIP', () {
    final service = File('lib/features/tools/document_tools_service.dart').readAsStringSync();
    final start = service.indexOf('Future<Map<String, int>> recoverLoosePortablePdfs');
    final end = service.indexOf('Future<String> _readPortableBackupType', start);
    final recovery = service.substring(start, end);
    expect(recovery, contains('retainedFolderPaths.add(path)'));
    expect(recovery, contains('await ensureFolderPath(path)'));
    expect(recovery, contains('reuseExistingPhysical: true'));
    expect(recovery, contains('targetFolderId: folderId'));
    expect(recovery, isNot(contains('deletePdf(')));
  });
}
