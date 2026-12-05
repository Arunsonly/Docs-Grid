import 'package:docs_grid/features/documents/data/duplicate_index.dart';
import 'package:docs_grid/features/documents/presentation/duplicate_selection.dart';
import 'package:flutter_test/flutter_test.dart';

DuplicateFile pdf(String uri, {bool grid = false}) => DuplicateFile(
  id: uri, uri: uri, name: 'Same.pdf', path: grid ? 'Grid Storage' : 'Phone',
  size: 100, grid: grid,
);

void main() {
  test('manual selection permits all copies even with same names', () {
    final a = pdf('a'), b = pdf('b'), c = pdf('c');
    final group = DuplicateGroup('digest', [a,b,c]);
    final s = DuplicateSelection();
    expect(s.toggle(group,a), isTrue);
    expect(s.toggle(group,b), isTrue);
    expect(s.toggle(group,c), isTrue);
    expect(s.targets(group), [a,b,c]);
    expect(s.allSelected(group), isTrue);
    expect(s.toggle(group,b), isTrue);
    expect(s.allSelected(group), isFalse);
    expect(s.keepers(group), [b]);
  });

  test('select extras prefers Grid and never silently undoes manual choices', () {
    final a = pdf('a'), g = pdf('grid',grid:true), b = pdf('b');
    final group = DuplicateGroup('digest',[a,g,b]);
    final s = DuplicateSelection();
    s.selectExtras([group]);
    expect(s.targets(group),[a,b]);
    expect(s.keepers(group),[g]);
    s.clear();
    s.toggle(group,g);
    s.selectExtras([group]);
    expect(s.targets(group),[g,b]);
    expect(s.keepers(group),[a]);
    s.toggle(group,a);
    expect(s.allSelected(group),isTrue);
    expect(s.extrasSelected([group]),isFalse);
    s.selectExtras([group]);
    expect(s.keepers(group),[g]);
    expect(s.extrasSelected([group]),isTrue);
  });

  test('separate groups and partial success keep only live selected copies', () {
    final a = pdf('a'), b = pdf('b'), c = pdf('c'), d = pdf('d');
    final g1 = DuplicateGroup('one',[a,b,c]);
    final g2 = DuplicateGroup('two',[d,pdf('e')]);
    final s = DuplicateSelection();
    s.selectExtras([g1,g2]);
    expect(s.count,3);
    s.reconcile([DuplicateGroup('one',[a,c]),g2]);
    expect(s.count,2);
    expect(s.targets(DuplicateGroup('one',[a,c])),[c]);
    s.reconcile([g2]);
    expect(s.count,1);
  });
}
