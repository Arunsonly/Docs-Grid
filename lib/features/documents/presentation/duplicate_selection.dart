import '../data/duplicate_index.dart';

/// Selection is scoped to a verified group and URI, never the display name.
/// Manual selection can include every copy; the screen warns and requires
/// explicit confirmation. Automatic extra-copy selection always retains one.
class DuplicateSelection {
  final Set<(String, String)> _selected = {};
  bool get isEmpty => _selected.isEmpty;
  int get count => _selected.length;
  bool contains(DuplicateGroup group, DuplicateFile file) =>
      _selected.contains((group.digest, file.uri));
  List<DuplicateFile> targets(DuplicateGroup group) =>
      group.files.where((file) => contains(group, file)).toList();
  List<DuplicateFile> keepers(DuplicateGroup group) =>
      group.files.where((file) => !contains(group, file)).toList()
        ..sort((a,b) => (b.grid ? 1 : 0).compareTo(a.grid ? 1 : 0));

  bool toggle(DuplicateGroup group, DuplicateFile file) {
    final key = (group.digest, file.uri);
    if (_selected.remove(key)) return true;
    if (!group.files.any((f) => f.uri == file.uri)) return false;
    _selected.add(key);
    return true;
  }

  void clear() => _selected.clear();

  /// Select extras only, not every file. Preserve an already unselected Grid
  /// copy when possible; otherwise preserve the first unselected Phone copy.
  void selectExtras(Iterable<DuplicateGroup> groups) {
    for (final group in groups) {
      final candidates = keepers(group);
      if (group.files.isEmpty) continue;
      final keeper = candidates.isNotEmpty ? candidates.first :
          (group.files.toList()..sort((a,b) => (b.grid ? 1 : 0).compareTo(a.grid ? 1 : 0))).first;
      remove(group, keeper);
      for (final file in group.files) {
        if (file.uri != keeper.uri) {
          _selected.add((group.digest, file.uri));
        }
      }
    }
  }

  void remove(DuplicateGroup group, DuplicateFile file) =>
      _selected.remove((group.digest, file.uri));

  bool allSelected(DuplicateGroup group) =>
      group.files.isNotEmpty && keepers(group).isEmpty;

  bool extrasSelected(Iterable<DuplicateGroup> groups) => groups.isNotEmpty &&
      groups.every((g) => keepers(g).length == 1);

  /// After a move or refresh, discard nonexistent selections only.
  void reconcile(Iterable<DuplicateGroup> groups) {
    final valid = <(String, String)>{};
    for (final group in groups) {
      for (final file in group.files) {
        valid.add((group.digest, file.uri));
      }
    }
    _selected.retainAll(valid);
  }
}
