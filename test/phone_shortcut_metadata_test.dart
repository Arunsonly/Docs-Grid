import 'dart:convert';

import 'package:docs_grid/features/documents/data/phone_shortcut_metadata.dart';
import 'package:docs_grid/features/documents/data/phone_star_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const uri = 'content://media/external_primary/file/910';
  const row = {'uri': uri, 'name': 'One.pdf', 'sizeBytes': 200};
  final original = jsonEncode(row);

  test('Unknown size, malformed and unlinked shortcuts retain their data', () {
    final pending = jsonEncode({...row, 'needsRelinking': true});
    final saved = [original, pending, 'bad json'];
    final scan = PhoneShortcutMetadata(saved)
      ..observe(uri, {...row, 'sizeBytes': 0, 'sizeKnown': false});
    expect(scan.refresh(saved), same(saved));
    final renamed = PhoneShortcutMetadata(saved)
      ..observe(uri, {...row, 'name': 'Two.pdf', 'sizeBytes': 0});
    final result = renamed.refresh(saved);
    expect(jsonDecode(result.first), {...row, 'name': 'Two.pdf', 'sizeBytes': 0});
    expect(result.skip(1), [pending, 'bad json']);
    expect(renamed.refresh(result), same(result));
  });

  test('Removing a star while a scan runs cannot resurrect it', () async {
    SharedPreferences.setMockInitialValues({PhoneStarRepository.storageKey: [original]});
    final prefs = await SharedPreferences.getInstance();
    final scan = PhoneShortcutMetadata([original])
      ..observe(uri, {...row, 'name': 'Two.pdf'});
    final removal = PhoneStarRepository.remove(uri);
    await PhoneStarRepository.refreshMetadata(prefs, scan);
    await removal;
    expect(prefs.getStringList(PhoneStarRepository.storageKey), isEmpty);
  });
}
