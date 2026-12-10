import 'dart:io';
import 'dart:async';

import 'package:docs_grid/core/storage/old_docsgrid_source_discovery.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory temporary;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('docsgrid_old_scan_');
  });
  tearDown(() async {
    if (await temporary.exists()) await temporary.delete(recursive: true);
  });

  test('missing managed roots are read-only and classify as fresh', () async {
    final root = Directory(p.join(temporary.path, 'DocsGrid'));
    expect(await OldDocsGridSourceDiscovery.findIn([root], strict: true), isNull);
    expect(await root.exists(), isFalse);
  });

  test('a partial canonical tree with only an old backup is detected', () async {
    final root = Directory(p.join(temporary.path, 'DocsGrid'));
    final archive = File(p.join(root.path, 'System', 'Backups', 'Database', 'old.zip'));
    await archive.parent.create(recursive: true);
    await archive.writeAsString('candidate archive');
    final found = await OldDocsGridSourceDiscovery.inspect(root, strict: true);
    expect(found?['detectedBackup'], 'true');
    expect(await Directory(p.join(root.path, 'My Files')).exists(), isFalse);
  });

  test('an empty canonical tree cannot hide a previous legacy PDF', () async {
    final root = Directory(p.join(temporary.path, 'DocsGrid'));
    await Directory(p.join(root.path, 'My Files', 'Folders')).create(recursive: true);
    await Directory(p.join(root.path, 'System')).create();
    final pdf = File(p.join(root.path, 'Folders', 'old.pdf'));
    await pdf.parent.create();
    await pdf.writeAsString('%PDF-1.4');
    final found = await OldDocsGridSourceDiscovery.inspect(root, strict: true);
    expect(found?['detectedPdfs'], 'true');
    expect(found?['libraryUri'], isNot(contains('My%20Files')));
    expect(await pdf.readAsString(), '%PDF-1.4');
  });

  test('deep library is checked completely and never altered by discovery', () async {
    final root = Directory(p.join(temporary.path, 'DocsGrid'));
    final deep = Directory(p.joinAll([root.path, 'Folders',
      ...List.generate(32, (i) => 'nested$i')]));
    await deep.create(recursive: true);
    expect(await OldDocsGridSourceDiscovery.inspect(root, strict: true), isNull);
    final pdf = File(p.join(deep.path, 'previous.PDF'));
    await pdf.writeAsString('%PDF-1.4 old deep PDF');
    final installed = DateTime.utc(2026, 11, 24);
    await pdf.setLastModified(installed.subtract(const Duration(days: 1)));
    final result = await OldDocsGridSourceDiscovery.inspect(root,
        strict: true, currentInstallAtUtc: installed);
    expect(result?['detectedPdfs'], 'true');
    expect(await pdf.readAsString(), '%PDF-1.4 old deep PDF');
    expect((await pdf.lastModified()).toUtc(), installed.subtract(const Duration(days: 1)));
  });

  test('over 4000 entries are not mistaken for an incomplete or fresh library', () async {
    final root = Directory(p.join(temporary.path, 'DocsGrid'));
    final library = Directory(p.join(root.path, 'My Files', 'Folders'));
    await library.create(recursive: true);
    // Small batches avoid opening thousands of file descriptors at once.
    for (var offset = 0; offset < 4200; offset += 100) {
      await Future.wait(List.generate(100, (i) =>
          File(p.join(library.path, 'note_${offset + i}.txt')).create()));
    }
    expect(await OldDocsGridSourceDiscovery.inspect(root, strict: true), isNull);
    final pdf = File(p.join(library.path, 'old.pdf'));
    await pdf.writeAsString('%PDF-1.4');
    expect((await OldDocsGridSourceDiscovery.inspect(root, strict: true))?['detectedPdfs'], 'true');
    expect(await library.list().length, 4201);
  });

  test('large discovery does not follow hidden folders or symbolic links', () async {
    final root = Directory(p.join(temporary.path, 'DocsGrid'));
    final library = Directory(p.join(root.path, 'Folders'));
    final hidden = Directory(p.join(library.path, '.hidden'));
    await hidden.create(recursive: true);
    await File(p.join(hidden.path, 'hidden.pdf')).writeAsString('%PDF-1.4');
    final outside = Directory(p.join(temporary.path, 'Downloads'));
    await outside.create();
    await File(p.join(outside.path, 'unrelated.pdf')).writeAsString('%PDF-1.4');
    if (!Platform.isWindows) {
      await Link(p.join(library.path, 'outside')).create(outside.path);
      await Link(p.join(library.path, 'cycle')).create(library.path);
    }
    expect(await OldDocsGridSourceDiscovery.inspect(root, strict: true), isNull);
  });

  test('snapshot date and meaningful rows prevent false recovery prompts', () async {
    final root = Directory(p.join(temporary.path, 'DocsGrid'));
    final snapshot = Directory(p.join(root.path, 'Database', 'snapshot_old'));
    await snapshot.create(recursive: true);
    final manifest = File(p.join(snapshot.path, 'manifest.json'));
    final installed = DateTime.utc(2026, 11, 24);
    await manifest.writeAsString('not JSON');
    expect(await OldDocsGridSourceDiscovery.inspect(root, strict: true), isNull);
    await manifest.writeAsString('{"format":"DocsGridPortableData","formatVersion":1,"createdAtUtc":"2026-11-25T00:00:00Z","tables":{"documents":1}}');
    expect(await OldDocsGridSourceDiscovery.inspect(root, strict: true, currentInstallAtUtc: installed), isNull);
    await manifest.writeAsString('{"format":"DocsGridPortableData","formatVersion":1,"createdAtUtc":"2026-11-23T00:00:00Z","tables":{"categories":4}}');
    expect(await OldDocsGridSourceDiscovery.inspect(root, strict: true, currentInstallAtUtc: installed), isNull);
    await manifest.writeAsString('{"format":"DocsGridPortableData","formatVersion":1,"createdAtUtc":"2026-11-23T00:00:00Z","tables":{"tags":1}}');
    expect((await OldDocsGridSourceDiscovery.inspect(root, strict: true,
        currentInstallAtUtc: installed))?['detectedSnapshot'], 'true');
  });

  test('first-launch probe shares one scan including an empty result', () async {
    final probe = FirstLaunchStorageProbe();
    final scan = Completer<Map<String, String>?>();
    var calls = 0;
    Future<Map<String, String>?> inspect() {
      calls++;
      return scan.future;
    }
    final a = probe.run(inspect);
    final b = probe.run(inspect);
    expect(identical(a, b), isTrue);
    scan.complete(null);
    expect(await a, isNull);
    expect(await b, isNull);
    expect(await probe.run(inspect), isNull);
    expect(calls, 1);
  });

  test('a failed probe is not fresh and can be retried after permission', () async {
    final probe = FirstLaunchStorageProbe();
    await expectLater(probe.run(() async => throw StateError('permission unavailable')),
        throwsStateError);
    final found = await probe.run(() async => {'detectedPdfs': 'true'},
        retryFailed: true);
    expect(found?['detectedPdfs'], 'true');
  });

  test('empty freshly initialized tree does NOT count as old user data', () async {
    final old = Directory(p.join(temporary.path, 'Android', 'media',
        'com.docsgrid.mobile'));
    for (final folder in [
      'My Files/Unfiled', 'My Files/Folders', 'System/Database',
      'System/Recovery', 'System/Backups/Full', 'System/Logs',
    ]) {
      await Directory(p.join(old.path, folder)).create(recursive: true);
    }
    final result = await OldDocsGridSourceDiscovery.inspect(old);
    expect(result, isNull);
  });

  test('existing completed metadata snapshot activates first-launch choice', () async {
    final old = Directory(p.join(temporary.path, 'com.docsgrid.mobile'));
    final snapshot = Directory(p.join(old.path, 'System', 'Database',
        'snapshot_20260101'));
    await snapshot.create(recursive: true);
    await Directory(p.join(old.path, 'My Files', 'Unfiled'))
        .create(recursive: true);
    final manifest = File(p.join(snapshot.path, 'manifest.json'));
    await manifest.writeAsString('''{"format":"DocsGridPortableData", "formatVersion":1, "tables":{"documents":1,"folders":0}}''');
    final found = await OldDocsGridSourceDiscovery.inspect(old);
    expect(found, isNotNull);
    expect(found!['detectedSnapshot'], 'true');
    expect(found['databaseUri'], contains('System/Database'));
    expect(await manifest.readAsString(), contains('DocsGridPortableData'),
        reason: 'Discovery must not mutate existing snapshots');
  });

  test('incomplete snapshot must not count as recoverable data', () async {
    final old = Directory(p.join(temporary.path, 'DocsGrid'));
    await Directory(p.join(old.path, 'Database', 'snapshot_incomplete'))
        .create(recursive: true);
    expect(await OldDocsGridSourceDiscovery.inspect(old), isNull);
  });

  test('previous PDF can be detected without an archived backup', () async {
    final old = Directory(p.join(temporary.path, 'DocsGrid'));
    final pdf = File(p.join(old.path, 'Folders', 'Insurance',
        'policy.pdf'));
    await pdf.parent.create(recursive: true);
    await pdf.writeAsString('%PDF-1.4\nold bytes');
    final found = await OldDocsGridSourceDiscovery.inspect(old);
    expect(found, isNotNull);
    expect(found!['detectedPdfs'], 'true');
    expect(found['libraryUri'], contains('/Folders/'));
    expect(await pdf.readAsString(), '%PDF-1.4\nold bytes');
  });

  test('previous A001 backup series is detected but not rewritten', () async {
    final old = Directory(p.join(temporary.path, 'com.docsgrid.mobile'));
    final base = File(p.join(old.path, 'System', 'Backups',
        'Full', 'A001', 'A001.zip'));
    await base.parent.create(recursive: true);
    await Directory(p.join(old.path, 'My Files', 'Unfiled'))
        .create(recursive: true);
    await base.writeAsString('old ZIP placeholder');
    final found = await OldDocsGridSourceDiscovery.inspect(old);
    expect(found, isNotNull);
    expect(found!['detectedBackup'], 'true');
    expect(await base.readAsString(), 'old ZIP placeholder');
  });

  test('same-install fresh PDFs never masquerade as prior installation', () async {
    final source = Directory(p.join(temporary.path, 'com.docsgrid.mobile'));
    final pdf = File(p.join(source.path, 'My Files', 'Unfiled',
        'new_today.pdf'));
    await pdf.parent.create(recursive: true);
    await Directory(p.join(source.path, 'System')).create();
    await pdf.writeAsString('%PDF-1.4');
    final installedYesterday = DateTime.now().toUtc()
        .subtract(const Duration(days: 1));
    expect(await OldDocsGridSourceDiscovery.inspect(source,
        currentInstallAtUtc: installedYesterday), isNull);
    final installedTomorrow = DateTime.now().toUtc()
        .add(const Duration(days: 1));
    expect(await OldDocsGridSourceDiscovery.inspect(source,
        currentInstallAtUtc: installedTomorrow), isNotNull);
  });

  test('old PDF remains discoverable after Android reinstall', () async {
    final old = Directory(p.join(temporary.path, 'DocsGrid'));
    final pdf = File(p.join(old.path, 'Documents', 'previous.pdf'));
    await pdf.parent.create(recursive: true);
    await pdf.writeAsString('%PDF-1.4');
    final oldTime = DateTime.utc(2025, 1, 1);
    await pdf.setLastModified(oldTime);
    final currentInstall = DateTime.utc(2026, 11, 23);
    final result = await OldDocsGridSourceDiscovery.inspect(old,
        currentInstallAtUtc: currentInstall);
    expect(result?['detectedPdfs'], 'true');
  });

  test('PDF saved seconds before a clean reinstall is still discovered', () async {
    final old = Directory(p.join(temporary.path, 'DocsGrid'));
    final pdf = File(p.join(old.path, 'My Files', 'Folders', 'Insurance',
        '2026', 'policy.pdf'));
    await pdf.parent.create(recursive: true);
    await Directory(p.join(old.path, 'System')).create();
    await pdf.writeAsString('%PDF-1.4');
    final installed = DateTime.utc(2026, 11, 24, 5);
    await pdf.setLastModified(installed.subtract(const Duration(seconds: 10)));
    final found = await OldDocsGridSourceDiscovery.inspect(old,
        currentInstallAtUtc: installed);
    expect(found?['detectedPdfs'], 'true');
    expect(found?['libraryUri'], contains('Folders'));
    expect(await pdf.readAsString(), '%PDF-1.4');
  });

  test('a random unrelated folder is NOT a valid DocsGrid source', () async {
    final other = Directory(p.join(temporary.path, 'Downloads'));
    await other.create();
    await File(p.join(other.path, 'notes.txt')).writeAsString('hello');
    expect(await OldDocsGridSourceDiscovery.inspect(other), isNull);
  });
}
