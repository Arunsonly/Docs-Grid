import 'package:flutter/foundation.dart';

import 'phone_direct_row.dart';
import 'phone_media_row.dart';

/// Shares equal, verified inventory snapshots without keeping a second strong
/// reference alive after both screens release them. Never supplies old rows
/// as current evidence: every publication must provide its own verified rows.
class PhoneSharedInventory {
  PhoneSharedInventory._();

  static final _byStorage = Expando<PhoneSharedInventory>('phone inventory');
  static PhoneSharedInventory forStorage(Object storage) =>
      _byStorage[storage] ??= PhoneSharedInventory._();

  String? _scope;
  WeakReference<List<Map<String, Object?>>>? _latest;

  List<Map<String, Object?>> publish(
      String scope, List<Map<String, Object?>> rows) {
    final previous = _scope == scope ? _latest?.target : null;
    if (identical(previous, rows)) return rows;
    // Fast path for simultaneous Home/Phone scans of the same ordered rows.
    if (previous != null && previous.length == rows.length) {
      var equal = true;
      for (var i = 0; i < rows.length; i++) {
        if (!mapEquals(previous[i], rows[i])) {
          equal = false;
          break;
        }
      }
      if (equal) return previous;
    }

    // Reuse unchanged records even after a scoped mutation or reordering.
    // Ambiguous/missing URIs are never interned.
    final priorByUri = <String, Map<String, Object?>>{};
    final ambiguous = <String>{};
    if (previous != null) {
      for (final row in previous) {
        final uri = row['uri'];
        if (uri is! String || uri.isEmpty) continue;
        if (priorByUri.containsKey(uri)) ambiguous.add(uri);
        priorByUri[uri] = row;
      }
    }
    final shared = List<Map<String, Object?>>.unmodifiable(rows.map((row) {
      final uri = row['uri'];
      final prior = uri is String && !ambiguous.contains(uri)
          ? priorByUri[uri] : null;
      if (prior != null && mapEquals(prior, row)) return prior;
      // Compact only changed rows, once, at the shared publication boundary.
      // Direct discovery already produces immutable rows on its fast path.
      if (row is PhoneDirectRow) return row;
      return PhoneMediaRow.tryCompact(row) ?? PhoneDirectRow.freeze(row);
    }));
    _scope = scope;
    _latest = WeakReference(shared);
    return shared;
  }
}
