import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'phone_portable_state.dart';
import 'phone_shortcut_metadata.dart';

/// Stars on Phone PDFs are URI references, not imported Grid document copies.
/// Changing Star cannot move, delete, or otherwise alter a source file.
class PhoneStarRepository {
  PhoneStarRepository._();

  static const storageKey = 'docsgrid_phone_starred_pdfs_v1';
  static Future<void>? _tail;
  static final _metadataChanges = StreamController<void>.broadcast();
  static Stream<void> get metadataChanges => _metadataChanges.stream;

  // Re-read under the toggle/remove lock so a scan cannot restore a removed star.
  static Future<void> refreshMetadata(
    SharedPreferences prefs,
    PhoneShortcutMetadata metadata, {
    Future<List<String>> Function(List<String>)? reconcile,
  }) => _exclusive(() async {
    final saved = prefs.getStringList(storageKey) ?? const <String>[];
    final next = metadata.refresh(reconcile == null ? saved : await reconcile(saved));
    if (identical(next, saved)) return;
    if (!await prefs.setStringList(storageKey, next)) {
      throw StateError('Could not refresh Phone Star metadata.');
    }
    _metadataChanges.add(null);
  });

  static Future<T> _exclusive<T>(Future<T> Function() action) async {
    final previous = _tail;
    final completer = Completer<void>();
    final current = completer.future;
    _tail = current;
    try {
      if (previous != null) await previous;
      return await action();
    } finally {
      if (identical(_tail, current)) _tail = null;
      completer.complete();
    }
  }

  static Future<List<Map<String, Object?>>> list() async {
    final prefs = await SharedPreferences.getInstance();
    final items = <Map<String, Object?>>[];
    for (final raw in prefs.getStringList(storageKey) ?? const <String>[]) {
      try {
        final item = jsonDecode(raw);
        if (item is Map && item['uri'] is String && item['name'] is String) {
          items.add(Map<String, Object?>.from(item));
        }
      } catch (_) {
        // Malformed optional metadata cannot prevent the Starred view opening.
      }
    }
    for (final unlinked in await PhonePortableState.pending()) {
      if (unlinked['wasStarred'] == true &&
          !items.any((item) => item['referenceId'] == unlinked['referenceId'])) {
        items.add(unlinked);
      }
    }
    return items;
  }

  /// Returns true if the PDF was added, false if an existing star was removed.
  static Future<bool> toggle({
    required String uri,
    required String name,
    String? folderPath,
    int sizeBytes = 0,
  }) => _exclusive(() async {
    if (uri.isEmpty) throw ArgumentError('PDF URI must not be empty.');
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(storageKey) ?? <String>[];
    final kept = <String>[];
    var wasStarred = false;
    for (final raw in saved) {
      try {
        final parsed = jsonDecode(raw);
        if (parsed is Map && parsed['uri'] == uri) {
          wasStarred = true;
          continue;
        }
      } catch (_) {}
      kept.add(raw);
    }
    if (!wasStarred) {
      kept.insert(0, jsonEncode({
        'referenceId': await PhoneReferenceIdentity.idForUri(uri),
        'uri': uri,
        'name': name,
        'folderPath': folderPath ?? '',
        'sizeBytes': sizeBytes,
        'starredAt': DateTime.now().toUtc().toIso8601String(),
      }));
    }
    if (!await prefs.setStringList(storageKey, kept)) {
      throw StateError('Could not save Phone Star preference.');
    }
    return !wasStarred;
  });

  /// Keep a starred PDF pointing to its provider's authoritative new URI.
  static Future<void> updateRenamedReference(
      String previousUri, String updatedUri, String updatedName) =>
      _exclusive(() async {
        final prefs = await SharedPreferences.getInstance();
        final old = prefs.getStringList(storageKey) ?? const <String>[];
        var changed = false;
        final next = <String>[];
        for (final raw in old) {
          try {
            final record = jsonDecode(raw);
            if (record is Map && record['uri'] == previousUri) {
              next.add(jsonEncode({
                ...Map<String, Object?>.from(record),
                'uri': updatedUri, 'name': updatedName,
              }));
              changed = true;
              continue;
            }
          } catch (_) { /* Preserve malformed legacy entries unchanged. */ }
          next.add(raw);
        }
        if (changed && !await prefs.setStringList(storageKey, next)) {
          throw StateError('Star reference update was not persisted.');
        }
      });

  /// Clean only a successfully deleted/moved source reference.
  static Future<void> remove(String uri) => _exclusive(() async {
    if (uri.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getStringList(storageKey) ?? const <String>[];
    final kept = <String>[];
    for (final raw in saved) {
      try {
        final value = jsonDecode(raw);
        if (value is Map && value['uri'] == uri) continue;
      } catch (_) {}
      kept.add(raw);
    }
    if (kept.length != saved.length &&
        !await prefs.setStringList(storageKey, kept)) {
      throw StateError('Could not remove stale Phone Star.');
    }
  });
}
