/// Adaptive cooperative work budget. Counts entries, not PDF bytes.
/// No entries are dropped and at most one batch runs between yields.
class PhoneScanBatchBudget {
  static const int minEntries = 16;
  static const int maxEntries = 128;
  static const int targetMicroseconds = 8000;
  int _entries = 0;
  int _limit = 64;

  int get limit => _limit;

  /// [elapsedMicroseconds] is measured since the previous yield.
  /// The caller resets its clock after a requested yield.
  bool record(int elapsedMicroseconds) {
    _entries++;
    if (_entries < _limit && elapsedMicroseconds < targetMicroseconds) {
      return false;
    }
    if (elapsedMicroseconds >= targetMicroseconds) {
      _limit = (_limit ~/ 2).clamp(minEntries, maxEntries).toInt();
    } else if (elapsedMicroseconds < targetMicroseconds ~/ 2) {
      _limit = (_limit * 2).clamp(minEntries, maxEntries).toInt();
    }
    _entries = 0;
    return true;
  }
}
