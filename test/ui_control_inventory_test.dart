import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Index UI callbacks and flag empty handlers and missing public screens', () {
    final screen = RegExp(r'class (\w+Screen) extends (?:Stateful|Stateless)Widget');
    final event = RegExp(r'\b(onPressed|onTap|onLongPress|onChanged|onSelected|onSubmitted|onDeleted|onDismissed|onDestinationSelected)\s*:');
    final empty = RegExp(r'^\s*\([^)]*\)\s*(?:async\s*)?\{\s*\}');
    final files = Directory('lib').listSync(recursive: true, followLinks: false)
        .whereType<File>().where((f) => f.path.endsWith('.dart')).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
    final suites = ['test/ui_screen_matrix_test.dart', 'test/ui_interaction_audit_test.dart']
        .map((path) => File(path).readAsStringSync()).join('\n');
    final gaps = <String>[];
    final names = <String>{};
    var total = 0;
    for (final file in files) {
      final path = file.path;
      final source = file.readAsStringSync();
      for (final match in screen.allMatches(source)) {
        final name = match[1]!;
        names.add(name);
        if (!name.startsWith('_') && !suites.contains('$name(')) {
          gaps.add('Add a screen fixture for $name in $file');
        }
      }
      final sites = <String>[];
      for (final match in event.allMatches(source)) {
        final line = '\n'.allMatches(source.substring(0, match.start)).length + 1;
        final action = match[1];
        final site = '$line/$action';
        sites.add(site);
        if (empty.hasMatch(source.substring(match.end))) {
          gaps.add('Empty action at $path:$site');
        }
      }
      if (sites.isNotEmpty) {
        total += sites.length;
        // Discovery only. A callback reference does not demonstrate a working action.
        debugPrint('UI sites $path $sites');
      }
    }
    debugPrint('UI inventory $total callback sites, screens $names');
    expect(names, containsAll(['DocumentsScreen', 'AppLockScreen', 'FoldersScreen']));
    expect(total, greaterThan(0));
    expect(gaps, isEmpty);
  });
}
