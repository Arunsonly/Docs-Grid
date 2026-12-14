import 'package:docs_grid/features/documents/data/phone_shortcut_view.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const uri = 'content://media/external_primary/file/42';
  const saved = <String, Object?>{
    'uri': uri, 'name': 'old.pdf', 'folderPath': 'Download', 'sizeBytes': 52,
    'referenceId': 'original', 'openedAt': 'yesterday', 'addedAt': 'Monday',
  };
  const star = {...saved, 'starredAt': 'Tuesday'};
  const fresh = <String, Object?>{
    'uri': uri, 'name': 'new.pdf', 'folderPath': 'Documents', 'sizeBytes': 99,
    'lastModified': 123, 'referenceId': 'wrong', 'openedAt': 'wrong',
  };

  test('late index and subsequent changes refresh both views without writes', () {
    final view = PhoneShortcutView()
      ..recent = [saved]
      ..starred = [star];
    expect(view.recent.single, saved);
    view.entries = [fresh];
    for (final item in [view.recent.single, view.starred.single]) {
      expect(item['name'], 'new.pdf');
      expect(item['sizeBytes'], 99);
      expect(item['folderPath'], 'Documents');
      expect(item['lastModified'], 123);
      expect(item['referenceId'], 'original');
      expect(item['openedAt'], 'yesterday');
      expect(item['addedAt'], 'Monday');
    }
    expect(view.starred.single['starredAt'], 'Tuesday');
    expect(view.recent, same(view.recent));
    view.entries = [{'uri': uri, 'size': 0, 'path': ''}];
    expect(view.recent.single['sizeBytes'], 0);
    expect(view.starred.single['folderPath'], '');
    view.entries = [];
    expect(view.recent.single, saved);
    expect(view.starred.single, star);
  });

  test('never match a copy by name, link pending items or resurrect a star', () {
    const pending = {...saved, 'needsRelinking': true};
    final other = {...saved, 'uri': 'file:///copy/old.pdf'};
    final view = PhoneShortcutView()
      ..entries = [
        {...other, 'isDirectory': true},
        {...other, 'isInaccessible': true},
        {...other, 'isInaccessibleSummary': true},
        {...saved, 'uri': 'file:///new/old.pdf', 'sizeBytes': 9},
        fresh,
      ]
      ..recent = [other, pending, saved]
      ..starred = [star];
    expect(view.recent.first, other);
    expect(view.recent[1], pending);
    expect(view.recent.last['name'], 'new.pdf');
    expect(view.starred.single['name'], 'new.pdf');
    view.starred = [];
    expect(view.starred, isEmpty);
    view.recent = [pending];
    expect(view.recent.single, pending);
    view.recent = [saved];
    view.entries = [{'uri': uri, 'sizeBytes': -1, 'name': ''}];
    expect(view.recent.single, saved);
  });
}
