import 'package:docs_grid/features/documents/data/phone_scan_batch_budget.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('fast entries increase batch size but never exceed the ceiling', () {
    final budget = PhoneScanBatchBudget();
    for (var i = 0; i < 63; i++) {
      expect(budget.record(1000), isFalse);
    }
    expect(budget.record(1000), isTrue);
    expect(budget.limit, 128);
    for (var i = 0; i < 127; i++) {
      expect(budget.record(1000), isFalse);
    }
    expect(budget.record(1000), isTrue);
    expect(budget.limit, 128);
  });

  test('slow entries yield promptly without dropping or accumulating work', () {
    final budget = PhoneScanBatchBudget();
    for (var i = 0; i < 100; i++) {
      expect(budget.record(9000), isTrue);
    }
    expect(budget.limit, PhoneScanBatchBudget.minEntries);
    for (var i = 0; i < 15; i++) {
      expect(budget.record(1000), isFalse);
    }
    expect(budget.record(1000), isTrue);
    expect(budget.limit, 32);
  });
}
