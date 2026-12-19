import 'dart:convert';
import 'dart:isolate';

import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/storage/grid_storage_boundary.dart';
import 'phone_pdf_storage_summary.dart';

typedef PhoneIndexRows = List<Map<String, Object?>>;
typedef PhoneIndexView = ({
  PhoneIndexRows entries,
  PhonePdfStorageSummary summary,
});

/// Display metadata only. A hit must never mark the live index as verified.
class PhoneIndexCache {
  static const summaryKey = 'docsgrid_phone_pdf_summary_v1';

  static PhonePdfStorageSummary? readSummary(
    SharedPreferences prefs, String roots, String grid, bool? access,
  ) {
    try {
      final raw = prefs.getString(summaryKey);
      if (raw == null || roots.isEmpty || access == null) return null;
      final data = jsonDecode(raw);
      if (data is! Map || data['roots'] != roots || data['grid'] != grid ||
          data['access'] != access || data['complete'] != true) {
        return null;
      }
      final bytes = data['bytes'];
      final count = data['count'];
      if (bytes is! int || bytes < 0 || count is! int || count < 0 ||
          (count == 0 && bytes != 0)) {
        return null;
      }
      return PhonePdfStorageSummary(
        knownBytes: bytes, pdfCount: count, complete: true,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveSummary(
    SharedPreferences prefs, String roots, String grid, bool? access,
    PhonePdfStorageSummary summary,
  ) async {
    if (!summary.complete || roots.isEmpty || access == null) {
      await prefs.remove(summaryKey);
      return;
    }
    final value = jsonEncode({
      'roots': roots, 'grid': grid, 'access': access, 'complete': true,
      'bytes': summary.knownBytes, 'count': summary.pdfCount,
    });
    if (prefs.get(summaryKey) != value) await prefs.setString(summaryKey, value);
  }

  // Only pure, sendable data crosses the isolate boundary. Keep small indexes
  // inline to avoid worker startup overhead. Never capture a State or plugin.
  static Future<PhoneIndexView?> decode(
    String raw, String roots, GridStorageBoundary boundary,
  ) async {
    if (raw.length < 65536) return _decode(raw, roots, boundary);
    return Isolate.run(() => _decode(raw, roots, boundary));
  }

  static PhoneIndexView? _decode(
    String raw, String roots, GridStorageBoundary boundary,
  ) {
    final data = jsonDecode(raw);
    if (data is! Map || data['rootSignature'] != roots ||
        data['gridRootSignature'] != boundary.signature ||
        data['entries'] is! List) {
      return null;
    }
    return _view((data['entries'] as List).map(
      (row) => Map<String, Object?>.from(row as Map),
    ), boundary);
  }

  static PhoneIndexView _view(
    Iterable<Map<String, Object?>> rows, GridStorageBoundary boundary,
  ) {
    final entries = boundary.filterEntries(rows);
    return (entries: entries, summary: PhonePdfStorageSummary.fromEntries(entries));
  }

  static Future<PhoneIndexView> prepare(
    PhoneIndexRows rows, GridStorageBoundary boundary,
  ) async {
    if (rows.length < 256) return _view(rows, boundary);
    return Isolate.run(() => _view(rows, boundary));
  }

  /// Both full and incremental callers supply already Grid-filtered rows.
  static Future<String> encode(PhoneIndexRows rows, String roots,
      String grid, Map<String, Object?> volumes) async {
    final data = {
      'rootSignature': roots,
      'gridRootSignature': grid,
      'mediaStoreVolumes': volumes,
      'entries': rows,
      'cachedAtUtc': DateTime.now().toUtc().toIso8601String(),
    };
    if (rows.length < 256) return jsonEncode(data);
    return Isolate.run(() => jsonEncode(data));
  }
}
