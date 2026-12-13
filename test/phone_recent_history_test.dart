import 'dart:convert';

import 'package:docs_grid/features/documents/data/phone_recent_history.dart';
import 'package:docs_grid/features/documents/data/phone_pdf_delta.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  String item(String uri, String name) => jsonEncode({
        'uri': uri, 'name': name, 'openedAt': '2026-11-17T11:00:00Z',
      });

  test('successful open publishes a durable Recent change to other tabs', () async {
    const uri = 'content://media/external_primary/file/101';
    final observed = PhoneRecentHistory.openedChanges.first.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(PhoneRecentHistory.storageKey)!;
      expect(jsonDecode(saved.first)['uri'], uri);
      expect(jsonDecode(saved.first)['openedAt'], isNotNull);
    });
    await PhoneRecentHistory.recordOpened(uri, 'Policy.pdf');
    await observed.timeout(const Duration(seconds: 2));
  });

  test('successful phone move removes only matching URI from durable Recent', () async {
    const moved = 'content://media/external_primary/file/1000702003';
    const retained = 'content://media/external_primary/file/44';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(PhoneRecentHistory.storageKey, [
      item(moved, '10th result.pdf'),
      item(retained, 'Other.pdf'),
      item(moved, 'Earlier duplicate move history'),
      'malformed older metadata',
    ]);
    expect(await PhoneRecentHistory.removeMovedSource(moved), isTrue);
    final recent = prefs.getStringList(PhoneRecentHistory.storageKey)!;
    expect(recent, hasLength(2));
    expect(recent.first, item(retained, 'Other.pdf'));
    expect(recent.last, 'malformed older metadata');
    expect(await PhoneRecentHistory.removeMovedSource(moved), isFalse,
        reason: 'A repeated move/refresh must never remove unrelated history.');
  });

  test('renamed PDF preserves its Opened time and completed-scan baseline', () async {
    const before = 'content://media/external_primary/file/120';
    const after = 'content://media/external_primary/file/230';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(PhoneRecentHistory.storageKey, [item(before, 'Old.pdf')]);
    await prefs.setString(PhoneRecentHistory.observedFilesKey,
        jsonEncode({'media:external_primary': [before]}));
    await PhoneRecentHistory.updateRenamedReference(before, after, 'New.pdf');
    final record = jsonDecode(
        prefs.getStringList(PhoneRecentHistory.storageKey)!.single) as Map;
    expect(record['uri'], after);
    expect(record['name'], 'New.pdf');
    expect(record['openedAt'], '2026-11-17T11:00:00Z');
    expect(jsonDecode(prefs.getString(PhoneRecentHistory.observedFilesKey)!),
        {'media:external_primary': [after]});
  });

  test('failed or duplicate move should not mutate phone history', () async {
    const source = 'content://media/external_primary/file/1000702003';
    final prefs = await SharedPreferences.getInstance();
    final original = [item(source, 'Insurance.pdf')];
    await prefs.setStringList(PhoneRecentHistory.storageKey, original);
    // The call to removeMovedSource is deliberately not made until the
    // repository has confirmed the source deletion and Grid import.
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), original);
    expect(await PhoneRecentHistory.removeMovedSource(''), isFalse);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), original);
  });

  test('authoritative MediaStore index purges older moved/deleted URI ghosts', () async {
    final prefs = await SharedPreferences.getInstance();
    const gone = 'content://media/external_primary/file/1000702003';
    const alive = 'content://media/external_primary/file/200';
    const saf = 'content://com.android.externalstorage.documents/document/primary';
    const local = 'file:///storage/emulated/0/Download/Document.pdf';
    await prefs.setStringList(PhoneRecentHistory.storageKey, [
      item(gone, '10th result.pdf'),
      item(alive, 'Still on Phone.pdf'),
      item(saf, 'SAF PDF.pdf'),
      item(local, 'Local.pdf'),
      'unparsed legacy entry',
    ]);
    expect(
      await PhoneRecentHistory.pruneAbsentMediaStoreUris(
          {alive}, scannedVolumes: {'external_primary'}), 1,
    );
    final saved = prefs.getStringList(PhoneRecentHistory.storageKey)!;
    expect(saved, hasLength(4));
    expect(saved, isNot(contains(item(gone, '10th result.pdf'))));
    expect(saved, contains(item(alive, 'Still on Phone.pdf')));
    expect(saved, contains(item(saf, 'SAF PDF.pdf')));
    expect(saved, contains(item(local, 'Local.pdf')));
    expect(saved, contains('unparsed legacy entry'));
    expect(await PhoneRecentHistory.pruneAbsentMediaStoreUris(
        {alive}, scannedVolumes: {'external_primary'}), 0);
  });


  test('verified incremental Phone baseline also prunes Recent without a second scan', () async {
    final prefs = await SharedPreferences.getInstance();
    const gone = 'content://media/external_primary/file/71';
    const alive = 'content://media/external_primary/file/72';
    const offline = 'content://media/1234-5678/file/73';
    await prefs.setStringList(PhoneRecentHistory.storageKey,
        [item(gone, 'Gone.pdf'), item(alive, 'Alive.pdf'), item(offline, 'Offline.pdf')]);
    final patched = PhonePdfDelta.apply(
      existing: [
        {'uri': gone, 'name': 'Gone.pdf', 'volumeName': 'external_primary'},
        {'uri': alive, 'name': 'Alive.pdf', 'volumeName': 'external_primary'},
      ],
      updates: [], touchedMediaUris: [gone], touchedLocalPaths: [],
    );
    expect(patched.changed, isTrue);
    expect(await PhoneRecentHistory.pruneAbsentMediaStoreUris(
      {for (final entry in patched.entries) entry['uri'] as String},
      scannedVolumes: {'external_primary'}), 1);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey),
      [item(alive, 'Alive.pdf'), item(offline, 'Offline.pdf')]);
  });

  test('an unavailable SD card volume is never pruned', () async {
    final prefs = await SharedPreferences.getInstance();
    const onSd = 'content://media/1234-5678/file/30';
    const missingOnMounted = 'content://media/external_primary/file/40';
    final sdHistory = item(onSd, 'Card policy.pdf');
    await prefs.setStringList(PhoneRecentHistory.storageKey, [
      sdHistory,
      item(missingOnMounted, 'Deleted phone.pdf'),
    ]);
    expect(
      await PhoneRecentHistory.pruneAbsentMediaStoreUris(
          {}, scannedVolumes: {'external_primary'}),
      1,
    );
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), [sdHistory]);
  });


  Map<String, Object?> scannedPdf(String uri, String name, {
    int lastModified = 1794904000000,
    String folder = 'Internal/Download',
  }) => {
    'uri': uri, 'name': name, 'sizeBytes': 100,
    'lastModified': lastModified, 'folderPath': folder,
    'isDirectory': false,
  };


  group('Phone Recent local PDF aliases', () {
    const scope = 'media:external_primary';
    const name = 'DocScanner 12 Dec 2026 19-38.pdf';
    const folder = 'Android/media/com.whatsapp/WhatsApp/Media/WhatsApp Documents/Private';
    const media = 'content://media/external_primary/file/123';
    final direct = Uri.file('/storage/emulated/0/$folder/$name').toString();
    Map<String, Object?> row(String uri) => scannedPdf(uri, name, folder: 'Internal/$folder');
    Future<int> scan(List<String> uris) => PhoneRecentHistory.observeCompletedScans({
      scope: uris.map(row).toList(),
    });
    Future<List<dynamic>> recent() async {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getStringList(PhoneRecentHistory.storageKey)!.map(jsonDecode).toList();
    }

    for (final reverse in [false, true]) {
      test('switch locator without re-adding or losing opened time, reverse=$reverse', () async {
        final first = reverse ? media : direct;
        final last = reverse ? direct : media;
        await scan([]);
        await scan([first]);
        await PhoneRecentHistory.recordOpened(first, name, folderPath: 'Internal/$folder');
        final prior = (await recent()).single;
        await scan([last]);
        await PhoneRecentHistory.pruneAbsentMediaStoreUris({last}, scannedVolumes: {'external_primary'});
        final current = (await recent()).single;
        expect(current['uri'], last);
        expect(current['addedAt'], prior['addedAt']);
        expect(current['openedAt'], prior['openedAt']);
        expect(await scan([last]), 0);
        expect((await recent()).single, current);
      });
    }

    test('unchanged scan repairs existing duplicate and retains unrelated records', () async {
      await scan([media]);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(PhoneRecentHistory.storageKey, [
        jsonEncode({...row(media), 'addedAt': '2026-12-13T07:32:00Z'}),
        jsonEncode({...row(direct), 'addedAt': '2026-12-13T00:02:00Z'}),
        'legacy',
      ]);
      expect(await scan([media]), 0);
      final saved = prefs.getStringList(PhoneRecentHistory.storageKey)!;
      expect(saved, hasLength(2));
      expect(saved.last, 'legacy');
      expect(jsonDecode(saved.first)['uri'], media);
      expect(jsonDecode(saved.first)['addedAt'], '2026-12-13T00:02:00Z');
    });

    test('same batch and subsequent open keep a single card', () async {
      await scan([]);
      await scan([direct, media]);
      expect(await recent(), hasLength(1));
      final other = (await recent()).single['uri'] == direct ? media : direct;
      await PhoneRecentHistory.recordOpened(other, name, folderPath: 'Internal/$folder');
      expect((await recent()).single['uri'], other);
    });

    test('different folders, case, storage volumes and opaque providers stay separate', () async {
      await scan([]);
      await scan([direct]);
      await PhoneRecentHistory.observeCompletedScans({
        scope: [
          row(direct),
          scannedPdf(media, name, folder: 'Internal/Other'),
          scannedPdf('content://media/external_primary/file/124', name.toLowerCase(),
              folder: 'Internal/$folder'),
          row('content://media/1234-5678/file/123'),
          row('content://cloud/documents/123'),
        ],
      });
      expect(await recent(), hasLength(5));
    });
  });

  test('Missing vs Deleted Detection: an incomplete scan cannot evict an offline PDF shortcut', () async {
    final prefs = await SharedPreferences.getInstance();
    const primary = 'content://media/external_primary/file/17';
    const sd = 'content://media/9999-1234/file/21';
    const saf = 'content://com.android.externalstorage.documents/document/primary%3AShared%2FUntitled%2FPolicy.pdf';
    final before = [
      item(primary, 'Primary.pdf'),
      item(sd, 'Offline SD PDF.pdf'),
      item(saf, 'Shared Untitled.pdf'),
    ];
    await prefs.setStringList(PhoneRecentHistory.storageKey, before);
    expect(await PhoneRecentHistory.pruneAbsentMediaStoreUris(
        {}, scannedVolumes: {}), 0);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), before);
    // Complete primary scan prunes ONLY one stale metadata shortcut.
    expect(await PhoneRecentHistory.pruneAbsentMediaStoreUris(
        {}, scannedVolumes: {'external_primary'}), 1);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey),
        [before[1], before[2]]);
    // A reconnected SD card showing the PDF leaves its saved URI intact.
    expect(await PhoneRecentHistory.pruneAbsentMediaStoreUris(
        {sd}, scannedVolumes: {'9999-1234'}), 0);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey),
        [before[1], before[2]]);
  });

  test('Phone baseline excludes old PDFs; next complete scan records Added once', () async {
    const scope = 'media:external_primary';
    const old = 'content://media/external_primary/file/1';
    const fresh = 'content://media/external_primary/file/2';
    final at = DateTime.utc(2026, 11, 17, 13, 0);
    expect(await PhoneRecentHistory.observeCompletedScans({
      scope: [scannedPdf(old, 'Old.pdf')],
    }, observedAt: at), 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), isNull);
    expect(await PhoneRecentHistory.observeCompletedScans({
      scope: [
        scannedPdf(old, 'Old.pdf'),
        scannedPdf(fresh, 'Fresh insurance.pdf'),
      ],
    }, observedAt: at), 1);
    final recent = prefs.getStringList(PhoneRecentHistory.storageKey)!;
    expect(recent, hasLength(1));
    final added = jsonDecode(recent.single) as Map;
    expect(added['name'], 'Fresh insurance.pdf');
    expect(added['addedAt'], at.toIso8601String());
    expect(added['openedAt'], isNull);
    expect(await PhoneRecentHistory.observeCompletedScans({
      scope: [
        scannedPdf(old, 'Old.pdf'),
        scannedPdf(fresh, 'Fresh insurance.pdf'),
      ],
    }), 0);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), recent);
  });

  test('Opened upgrades Added without creating a second Phone Recent entry', () async {
    const scope = 'media:external_primary';
    const uri = 'content://media/external_primary/file/22';
    await PhoneRecentHistory.observeCompletedScans({scope: []});
    await PhoneRecentHistory.observeCompletedScans({
      scope: [scannedPdf(uri, 'Result.pdf')],
    }, observedAt: DateTime.utc(2026, 11, 17, 7));
    await PhoneRecentHistory.recordOpened(
      uri, 'Result.pdf', sizeBytes: 100,
      openedAt: DateTime.utc(2026, 11, 17, 10),
    );
    final prefs = await SharedPreferences.getInstance();
    final recents = prefs.getStringList(PhoneRecentHistory.storageKey)!;
    expect(recents, hasLength(1));
    final opened = jsonDecode(recents.single) as Map;
    expect(opened['addedAt'], DateTime.utc(2026, 11, 17, 7).toIso8601String());
    expect(opened['openedAt'], DateTime.utc(2026, 11, 17, 10).toIso8601String());
    expect(opened['name'], 'Result.pdf');
    expect(await PhoneRecentHistory.observeCompletedScans({
      scope: [scannedPdf(uri, 'Result.pdf')],
    }), 0);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), recents);
  });

  test('SD reconnect and first SAF scan do not flood old phone files', () async {
    const primary = 'media:external_primary';
    const sd = 'media:1234-5678';
    const saf = 'root:content://provider/tree/document';
    final primaryOld = scannedPdf('content://media/external_primary/file/7', 'Phone.pdf');
    final sdOld = scannedPdf('content://media/1234-5678/file/11', 'Card.pdf');
    final safOld = scannedPdf('content://provider/document/1', 'SAF.pdf');
    await PhoneRecentHistory.observeCompletedScans({
      primary: [primaryOld],
      sd: [sdOld],
    });
    expect(await PhoneRecentHistory.observeCompletedScans({
      primary: [primaryOld],
    }), 0);
    expect(await PhoneRecentHistory.observeCompletedScans({
      sd: [sdOld],
      saf: [safOld],
    }), 0);
    expect(await PhoneRecentHistory.observeCompletedScans({
      sd: [sdOld, scannedPdf('content://media/1234-5678/file/12', 'New card.pdf')],
      saf: [safOld, scannedPdf('content://provider/document/2', 'New SAF.pdf')],
    }), 2);
    final recent = (await SharedPreferences.getInstance())
        .getStringList(PhoneRecentHistory.storageKey)!;
    expect(recent, hasLength(2));
    expect(recent.map((s) => jsonDecode(s)['name']).toSet(),
        {'New card.pdf', 'New SAF.pdf'});
  });

  test('Clear Recent preserves new-file baseline and only future files reappear', () async {
    const scope = 'media:external_primary';
    final old = scannedPdf('content://media/external_primary/file/1', 'Old.pdf');
    final newer = scannedPdf('content://media/external_primary/file/2', 'New.pdf');
    await PhoneRecentHistory.observeCompletedScans({scope: [old]});
    await PhoneRecentHistory.observeCompletedScans({scope: [old, newer]});
    await PhoneRecentHistory.clearRecent();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), isNull);
    expect(await PhoneRecentHistory.observeCompletedScans({scope: [old, newer]}), 0);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), isNull);
    await PhoneRecentHistory.observeCompletedScans({
      scope: [old, newer, scannedPdf('content://media/external_primary/file/3', 'Latest.pdf')],
    });
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), hasLength(1));
  });

  test('1000 existing PDFs are baseline-only; newest 20 of next 30 appear', () async {
    const scope = 'media:external_primary';
    final many = List.generate(1000, (i) =>
        scannedPdf('content://media/external_primary/file/$i', 'Stored $i.pdf'));
    expect(await PhoneRecentHistory.observeCompletedScans({scope: many}), 0);
    final newFiles = List.generate(30, (i) => scannedPdf(
      'content://media/external_primary/file/${1000 + i}',
      'New $i.pdf', lastModified: 1794904000000 + i * 1000,
    ));
    expect(await PhoneRecentHistory.observeCompletedScans({
      scope: [...many, ...newFiles],
    }), 30);
    final prefs = await SharedPreferences.getInstance();
    final recent = prefs.getStringList(PhoneRecentHistory.storageKey)!;
    expect(recent, hasLength(20));
    expect(jsonDecode(recent.first)['name'], 'New 29.pdf');
    expect(jsonDecode(recent.last)['name'], 'New 10.pdf');
    expect(await PhoneRecentHistory.observeCompletedScans({
      scope: [...many, ...newFiles],
    }), 0);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), recent);
  });

  test('exclude Grid-managed folders, inaccessibles and non-PDF files', () async {
    const scope = 'root:file:///storage/emulated/0';
    await PhoneRecentHistory.observeCompletedScans({scope: []});
    final count = await PhoneRecentHistory.observeCompletedScans({
      scope: [
        scannedPdf('file:///root/real.pdf', 'Real.pdf'),
        scannedPdf('file:///root/grid-new.pdf', 'GridNew.pdf',
            folder: 'Android/media/com.docsgrid.mobile/My Files/Folders/Insurance'),
        scannedPdf('file:///root/grid.pdf', 'Grid.pdf',
            folder: 'Android/media/com.docsgrid/My Files/Folders/Insurance'),
        scannedPdf('file:///root/recycle.pdf', 'Old.pdf',
            folder: 'Android/media/docsgrid/Recycle'),
        {'uri': 'file:///root/text.txt', 'name': 'text.txt'},
        {'uri': 'file:///root/missing.pdf', 'name': 'missing.pdf',
          'isInaccessible': true},
      ],
    });
    expect(count, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(jsonDecode(prefs.getStringList(PhoneRecentHistory.storageKey)!.single)['name'], 'Real.pdf');
  });

  test('empty/unrecognized recent preferences do not trigger removal', () async {
    expect(await PhoneRecentHistory.removeMovedSource('content://media/nope'),
        isFalse);
    expect(await PhoneRecentHistory.pruneAbsentMediaStoreUris(
        {}, scannedVolumes: {}), 0);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), isNull);
  });

  group('File-operation cross-component regression contracts', () {
    const scope = 'media:external_primary';
    const media = 'content://media/external_primary/file/910';
    const unrelatedUri = 'content://media/external_primary/file/911';
    const copyUri = 'content://media/external_primary/file/912';
    const folder = 'Internal/Download';
    final addedAt = DateTime.utc(2026, 12, 12, 8);
    final openedAt = DateTime.utc(2026, 12, 12, 9);

    Map<String, Object?> row(String uri, String name, String path, int size) => {
      ...scannedPdf(uri, name, folder: path),
      'volumeName': 'external_primary',
      'sizeBytes': size,
      'sizeKnown': true,
    };

    Future<List<Map<String, dynamic>>> saved() async {
      final prefs = await SharedPreferences.getInstance();
      return (prefs.getStringList(PhoneRecentHistory.storageKey) ?? [])
          .map((raw) => Map<String, dynamic>.from(jsonDecode(raw) as Map))
          .toList();
    }

    Future<void> seed(Map<String, Object?> original,
        Map<String, Object?> unrelated) async {
      await PhoneRecentHistory.observeCompletedScans({scope: [unrelated]});
      await PhoneRecentHistory.observeCompletedScans(
        {scope: [unrelated, original]}, observedAt: addedAt,
      );
      await PhoneRecentHistory.recordOpened(
        original['uri'] as String, original['name'] as String,
        folderPath: original['folderPath'] as String,
        sizeBytes: original['sizeBytes'] as int, openedAt: openedAt,
      );
      await PhoneRecentHistory.recordOpened(
        unrelated['uri'] as String, unrelated['name'] as String,
        folderPath: unrelated['folderPath'] as String,
        sizeBytes: unrelated['sizeBytes'] as int, openedAt: openedAt,
      );
    }

    for (final operation in ['size', 'rename', 'move']) {
      for (final incremental in [false, true]) {
        test('Existing MediaStore URI: $operation reaches durable Recent '
            '(incremental=$incremental)', () async {
          final original = row(media, 'Policy.pdf', folder, 100);
          final unrelated = row(unrelatedUri, 'Policy.pdf', 'Internal/Other', 100);
          await seed(original, unrelated);
          final before = await saved();
          final previous = before.singleWhere((r) => r['uri'] == media);
          final unchanged = before.singleWhere((r) => r['uri'] == unrelatedUri);
          final updated = row(media,
            operation == 'rename' ? 'Renamed.pdf' : 'Policy.pdf',
            operation == 'move' ? 'Internal/Insurance' : folder,
            operation == 'size' ? 9000 : 100);
          final current = incremental
              ? PhonePdfDelta.apply(
                  existing: [original, unrelated], updates: [updated],
                  touchedMediaUris: [media], touchedLocalPaths: [],
                ).entries
              : [updated, unrelated];
          expect(current.singleWhere((r) => r['uri'] == media), updated);
          expect(current.singleWhere((r) => r['uri'] == unrelatedUri), unrelated);
          // Run the same completed-baseline pipeline as the screen, NOT the
          // explicit rename helper. External changes must reach saved history.
          expect(await PhoneRecentHistory.observeCompletedScans({scope: current}), 0);
          await PhoneRecentHistory.pruneAbsentMediaStoreUris(
            {media, unrelatedUri}, scannedVolumes: {'external_primary'},
          );
          final after = await saved();
          expect(after, hasLength(2));
          expect(after.singleWhere((r) => r['uri'] == unrelatedUri), unchanged);
          final actual = after.singleWhere((r) => r['uri'] == media);
          expect({
            'name': actual['name'], 'folderPath': actual['folderPath'],
            'sizeBytes': actual['sizeBytes'], 'referenceId': actual['referenceId'],
            'addedAt': actual['addedAt'], 'openedAt': actual['openedAt'],
          }, {
            'name': updated['name'], 'folderPath': updated['folderPath'],
            'sizeBytes': updated['sizeBytes'], 'referenceId': previous['referenceId'],
            'addedAt': previous['addedAt'], 'openedAt': previous['openedAt'],
          });
          expect(await PhoneRecentHistory.observeCompletedScans({scope: current}), 0);
          expect(await saved(), after, reason: 'Repeated scan must be idempotent');
        });
      }
    }

    test('Direct-file size change refreshes existing Recent without a new Added event', () async {
      const direct = 'file:///storage/emulated/0/Download/Policy.pdf';
      final original = row(direct, 'Policy.pdf', folder, 100);
      final unrelated = row(unrelatedUri, 'Other.pdf', folder, 200);
      await seed(original, unrelated);
      final before = await saved();
      final prior = before.singleWhere((r) => r['uri'] == direct);
      final changed = {...original, 'sizeBytes': 9000};
      expect(await PhoneRecentHistory.observeCompletedScans(
        {scope: [changed, unrelated]},
      ), 0);
      final after = await saved();
      expect(after, hasLength(2));
      final actual = after.singleWhere((r) => r['uri'] == direct);
      expect(actual['sizeBytes'], 9000);
      expect(actual['addedAt'], prior['addedAt']);
      expect(actual['openedAt'], prior['openedAt']);
      expect(actual['referenceId'], prior['referenceId']);
      expect(after.singleWhere((r) => r['uri'] == unrelatedUri),
        before.singleWhere((r) => r['uri'] == unrelatedUri));
    });

    test('Copy with identical name and size remains independent; delete only the copy', () async {
      final original = row(media, 'Policy.pdf', folder, 100);
      final unrelated = row(unrelatedUri, 'Other.pdf', folder, 200);
      await seed(original, unrelated);
      final before = await saved();
      final copied = row(copyUri, 'Policy.pdf', 'Internal/Insurance', 100);
      final patch = PhonePdfDelta.apply(
        existing: [original, unrelated], updates: [copied],
        touchedMediaUris: [copyUri], touchedLocalPaths: [],
      );
      expect(patch.entries, hasLength(3));
      expect(await PhoneRecentHistory.observeCompletedScans({scope: patch.entries}), 1);
      final after = await saved();
      expect(after, hasLength(3));
      for (final previous in before) {
        expect(after.singleWhere((r) => r['uri'] == previous['uri']), previous);
      }
      final copy = after.singleWhere((r) => r['uri'] == copyUri);
      expect(copy['folderPath'], 'Internal/Insurance');
      expect(copy['name'], 'Policy.pdf');
      expect(copy['sizeBytes'], 100);
      expect(copy['referenceId'], isNot(
        before.singleWhere((r) => r['uri'] == media)['referenceId']));
      expect(await PhoneRecentHistory.observeCompletedScans({scope: patch.entries}), 0);
      expect(await saved(), after);
      expect(await PhoneRecentHistory.pruneAbsentMediaStoreUris(
        {media, unrelatedUri}, scannedVolumes: {},
      ), 0, reason: 'Incomplete verification cannot remove a shortcut');
      expect(await saved(), after);
      final deletion = PhonePdfDelta.apply(
        existing: patch.entries, updates: [],
        touchedMediaUris: [copyUri], touchedLocalPaths: [],
      );
      expect(await PhoneRecentHistory.observeCompletedScans({scope: deletion.entries}), 0);
      expect(await PhoneRecentHistory.pruneAbsentMediaStoreUris(
        {media, unrelatedUri}, scannedVolumes: {'external_primary'},
      ), 1);
      expect(await saved(), before);
    });
  });

}
