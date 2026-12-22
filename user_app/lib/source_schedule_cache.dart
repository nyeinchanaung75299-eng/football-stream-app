import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'error_logging.dart';
import 'football_english.dart';

class SourceScheduleCache {
  const SourceScheduleCache._();

  // V32: last encoded snapshot per source, to skip unchanged writes.
  static final _lastEncoded = <String, String>{};

  static String _cacheKey(String name) => 'viewer_source_cache_v1_$name';

  // Store public display/schedule data only. Provider stream credentials,
  // DRM information and headers must never be written to browser storage.
  // V3-41: allowlist only. Anchors keep identity fields; referer /
  // origin / user_agent / page_url / player_url / notes never persist.
  static const _allowedFields = <String>{
    'id', 'match_id', 'source_match_id', 'source', 'league', 'league_name',
    'competition', 'home_team', 'away_team', 'home_team_name',
    'away_team_name', 'home_team_logo', 'away_team_logo', 'team1', 'team2',
    'match_time', 'kickoff_at', 'start_time', 'is_live', 'status',
    'stream_count', 'anchor_count', 'anchors',
    // V-26 safe display fields so restored rows keep logos/labels.
    'home_logo', 'away_logo', 'logo', 'logo_url', 'home_team_logo_url',
    'away_team_logo_url', 'source_id', 'original_home_team',
    'original_away_team', 'civil_date', 'time_label', 'kickoff_label',
    'date_label', 'score', 'home_score', 'away_score',
  };
  static const _allowedAnchorFields = <String>{
    'room_num', 'nick_name', 'name', 'label',
  };

  static dynamic _safeSourceCacheValue(dynamic value) {
    if (value is List) return value.map(_safeSourceCacheValue).toList();
    if (value is Map) {
      return <String, dynamic>{
        for (final entry in value.entries)
          if (_allowedFields.contains(entry.key.toString().toLowerCase()))
            entry.key.toString(): entry.key.toString() == 'anchors' &&
                    entry.value is List
                ? [
                    for (final anchor in entry.value as List)
                      if (anchor is Map)
                        {
                          for (final field in anchor.entries)
                            if (_allowedAnchorFields
                                .contains(field.key.toString()))
                              field.key.toString(): field.value,
                        },
                  ]
                : _safeSourceCacheValue(entry.value),
      };
    }
    return value;
  }

  static Future<void> save(
    String source,
    List<Map<String, dynamic>> rows,
  ) async {
    final fetchedAt = DateTime.now().toUtc();
    try {
      // V32: cap rows/size and skip the write when content is unchanged
      // (fetched_at alone must not churn SharedPreferences every load).
      final matches = _safeSourceCacheValue(rows.take(500).toList());
      final contentKey = jsonEncode(matches);
      if (_lastEncoded[source] == contentKey) {
        // V-26: unchanged content still refreshes fetched_at (throttled)
        // so a long-running app does not let last-good cache expire.
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_cacheKey(source));
        final decoded = raw == null ? null : jsonDecode(raw);
        final fetched = decoded is Map
            ? DateTime.tryParse(decoded['fetched_at']?.toString() ?? '')
            : null;
        if (fetched == null ||
            DateTime.now().toUtc().difference(fetched.toUtc()) >
                const Duration(hours: 1)) {
          await prefs.setString(
            _cacheKey(source),
            jsonEncode({
              'fetched_at': fetchedAt.toIso8601String(),
              'matches': matches,
            }),
          );
        }
        return;
      }
      final encoded = jsonEncode({
        'fetched_at': fetchedAt.toIso8601String(),
        'matches': matches,
      });
      if (encoded.length > 1024 * 1024) return;
      final prefs = await SharedPreferences.getInstance();
      final written = await prefs.setString(_cacheKey(source), encoded);
      // V3-41: only remember the snapshot after a successful write.
      if (written) _lastEncoded[source] = contentKey;
    } catch (error, stack) {
      logCaughtError('schedule cache write', error, stack);
    }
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
    } catch (error, stack) {
      logCaughtError('source_schedule_cache', error, stack);
      return null;
    }
  }
}
