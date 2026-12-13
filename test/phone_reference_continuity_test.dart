import 'dart:convert';

import 'package:docs_grid/features/documents/data/phone_portable_state.dart';
import 'package:docs_grid/features/documents/data/phone_star_repository.dart';
import 'package:docs_grid/features/documents/data/phone_recent_history.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const file = 'file:///storage/emulated/0/Download/A.pdf';
  const media = 'content://media/external_primary/file/19';
  const folder = 'Internal/Download';
  const name = 'A.pdf';
  const scope = 'media:external_primary';
  const base = {
    'uri': file,
    'name': name,
    'folderPath': folder,
    'sizeBytes': 123,
  };
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await PhoneStarRepository.toggle(
      uri: file,
      name: name,
      folderPath: folder,
      sizeBytes: 123,
    );
    await PhoneRecentHistory.recordOpened(
      file,
      name,
      folderPath: folder,
      sizeBytes: 123,
    );
  });
  test(
    'star and recent agree after direct to MediaStore registration',
    () async {
      await PhoneRecentHistory.observeCompletedScans({
        scope: [
          {...base, 'whatsappDirect': true},
        ],
      });
      await PhoneRecentHistory.observeCompletedScans({
        scope: [
          {...base, 'uri': media},
        ],
      });
      final p = await SharedPreferences.getInstance();
      final r = jsonDecode(
        p.getStringList(PhoneRecentHistory.storageKey)!.single,
      );
      final s = (await PhoneStarRepository.list()).single;
      expect(r['uri'], media);
      expect(s['uri'], r['uri']);
      expect(s['referenceId'], r['referenceId']);
    },
  );
  test('MediaStore reconciles a star even when Recent is empty', () async {
    await PhoneRecentHistory.removeMovedSource(file);
    final original = (await PhoneStarRepository.list()).single;
    await PhoneRecentHistory.observeCompletedScans({
      scope: [
        {...base, 'uri': media},
      ],
    });
    final star = (await PhoneStarRepository.list()).single;
    expect(star['uri'], media);
    expect(star['referenceId'], original['referenceId']);
    expect(star['starredAt'], original['starredAt']);
  });
  test('second backup still carries pending choice', () async {
    final b = await PhonePortableState.capture();
    SharedPreferences.setMockInitialValues({});
    await PhonePortableState.restoreAsPending(b);
    expect(await PhonePortableState.pending(), hasLength(1));
    final b2 = await PhonePortableState.capture();
    expect(b2['stars'], hasLength(1));
    expect(b2['recent'], hasLength(1));
    expect((b2['recent'] as List).single['uri'], file);
    final pendingStar = (await PhoneStarRepository.list()).single;
    expect(pendingStar['uri'], startsWith('missing://phone-reference/'));
    expect(pendingStar['needsRelinking'], true);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList(PhoneStarRepository.storageKey), isNull);
    expect(prefs.getStringList(PhoneRecentHistory.storageKey), isNull);
    expect((await PhonePortableState.pending()).single['needsRelinking'], true);
  });
  test('relink keeps original openedAt and starredAt', () async {
    final b = await PhonePortableState.capture();
    SharedPreferences.setMockInitialValues({});
    await PhonePortableState.restoreAsPending(b);
    final id =
        (await PhonePortableState.pending()).single['referenceId'] as String;
    await PhonePortableState.relink(
      referenceId: id,
      selectedUri: media,
      selectedName: name,
    );
    final after = await PhonePortableState.capture();
    expect(
      (after['stars'] as List).first['starredAt'],
      (b['stars'] as List).first['starredAt'],
    );
    expect(
      (after['recent'] as List).first['openedAt'],
      (b['recent'] as List).first['openedAt'],
    );
  });
  test('same URI update keeps unrelated copy independent', () async {
    await PhoneRecentHistory.observeCompletedScans({
      scope: [
        {...base, 'sizeBytes': 410},
        {
          ...base,
          'uri': 'file:///storage/emulated/0/Other/A.pdf',
          'folderPath': 'Internal/Other',
          'sizeBytes': 991,
        },
      ],
    });
    expect((await PhoneStarRepository.list()).single['sizeBytes'], 410);
  });
}
