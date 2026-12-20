import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'football_english.dart';

class SourceScheduleCache {
  const SourceScheduleCache._();

  static final _savedAt = <String, DateTime>{};
  // V32: last encoded snapshot per source, to skip unchanged writes.
  static final _lastEncoded = <String, String>{};

  static DateTime? savedAt(String source) => _savedAt[source];

  static String _cacheKey(String name) => 'viewer_source_cache_v1_$name';

  // Store public display/schedule data only. Provider stream credentials,
  // DRM information and headers must never be written to browser storage.
  static dynamic _safeSourceCacheValue(dynamic value) {
    if (value is List) return value.map(_safeSourceCacheValue).toList();
    if (value is Map) {
      const blocked = <String>{
        'stream_url',
        'url',
        'key_id',
        'key_data',
        'token',
        'headers',
        'authorization',
        'cookie',
        'license_url',
        // Backend-3: the license URL carries the encrypted session
        // token, so it is a credential and must never be persisted.
        'clearkey_license_url',
        'clearkeylicenseurl',
        'routefallbacklicenseurl',
        'route_fallback_license_url',
        'drm',
        'stream_links',
        'secret',
        'access_token',
        'refresh_token',
      };
      return <String, dynamic>{
        for (final entry in value.entries)
          if (!blocked.contains(entry.key.toString().toLowerCase()))
            entry.key.toString(): _safeSourceCacheValue(entry.value),
      };
    }
    return value;
  }

  static Future<void> save(
    String source,
    List<Map<String, dynamic>> rows,
  ) async {
    final fetchedAt = DateTime.now().toUtc();
    _savedAt[source] = fetchedAt;
    try {
      // V32: cap rows/size and skip the write when content is unchanged
      // (fetched_at alone must not churn SharedPreferences every load).
      final matches = _safeSourceCacheValue(rows.take(500).toList());
      final contentKey = jsonEncode(matches);
      if (_lastEncoded[source] == contentKey) return;
      final encoded = jsonEncode({
        'fetched_at': fetchedAt.toIso8601String(),
        'matches': matches,
      });
      if (encoded.length > 1024 * 1024) return;
      _lastEncoded[source] = contentKey;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_cacheKey(source), encoded);
    } catch (_) {}
  }

  static Future<List<Map<String, dynamic>>?> load(String requested) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey(requested));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['matches'] is! List) return null;
      final fetched = DateTime.tryParse(
        decoded['fetched_at']?.toString() ?? '',
      );
      // V32: reject future timestamps too.
      if (fetched == null ||
          fetched.toUtc().isAfter(DateTime.now().toUtc()) ||
          DateTime.now().toUtc().difference(fetched.toUtc()) >
              const Duration(hours: 12)) {
        return null;
      }
      _savedAt.putIfAbsent(requested, () => fetched.toUtc());
      // Last-good fallback (owner-approved 2026-12-19): keep the snapshot
      // for up to 12 hours so an outage shows saved matches instead of an
      // unavailable screen, but drop rows whose kickoff is long past.
      final cutoff = DateTime.now().toUtc().subtract(
        const Duration(hours: 4),
      );
      return (decoded['matches'] as List)
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .map((row) => englishSourceMatch(row, requested))
          .where((row) {
            final kickoff = DateTime.tryParse(
              row['match_time']?.toString() ?? '',
            )?.toUtc();
            return kickoff == null || kickoff.isAfter(cutoff);
          })
          .toList();
    } catch (_) {
      return null;
    }
  }
}
