import 'dart:convert';
import '../services/error_logging.dart';

/// Pure helpers for Admin improvements (B2/F6/F7). No I/O here so every
/// rule is unit-testable and reused by the screens that wire it up.

// #23 Duplicate match check: tolerant team-name matching.
String normalizeTeamName(String raw) {
  var value = raw.toLowerCase().trim();
  value = value.replaceAll(RegExp(r'[._\-/]'), ' ');
  value = value.replaceAll(RegExp(r'\b(fc|cf|sc|afc|club|the)\b'), ' ');
  return value.replaceAll(RegExp(r'\s+'), ' ').trim();
}

bool isDuplicateMatch({
  required String home,
  required String away,
  required DateTime kickoff,
  required Iterable<Map<String, dynamic>> existing,
  Duration window = const Duration(hours: 3),
}) {
  final h = normalizeTeamName(home);
  final a = normalizeTeamName(away);
  if (h.isEmpty || a.isEmpty) return false;
  for (final row in existing) {
    final rh = normalizeTeamName('${row['home_team'] ?? ''}');
    final ra = normalizeTeamName('${row['away_team'] ?? ''}');
    final samePair = (rh == h && ra == a) || (rh == a && ra == h);
    if (!samePair) continue;
    final at = DateTime.tryParse('${row['kickoff_at'] ?? ''}');
    if (at == null || at.toUtc().difference(kickoff.toUtc()).abs() <= window) {
      return true;
    }
  }
  return false;
}

// #22 Bulk line import: one line per row, `label | url` or bare URL,
// `#EXTINF` M3U pairs also accepted. Duplicates (existing + within the
// paste) are dropped and reported via [BulkParseResult.skipped].
class BulkLine {
  const BulkLine(this.label, this.url, this.type,
      {this.referer = '', this.origin = '', this.userAgent = ''});
  final String label;
  final String url;
  final String type;
  final String referer;
  final String origin;
  final String userAgent;
}

class BulkParseResult {
  const BulkParseResult(this.lines,
      {this.duplicates = 0, this.invalid = 0, this.capped = 0});
  final List<BulkLine> lines;
  final int duplicates;
  final int invalid;
  final int capped;
  int get skipped => duplicates + invalid + capped;
}

/// Dedupe identity: scheme+host are case-insensitive, but path/query
/// (signed tokens) are case-sensitive and must not be folded (A-12).
String bulkUrlKey(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.host.isEmpty) return url.trim();
  final port = uri.hasPort ? ':${uri.port}' : '';
  final query = uri.hasQuery ? '?${uri.query}' : '';
  final fragment = uri.hasFragment ? '#${uri.fragment}' : '';
  return '${uri.scheme.toLowerCase()}://${uri.host.toLowerCase()}$port'
      '${uri.path}$query$fragment';
}

String streamTypeOf(String url) {
  final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
  if (path.endsWith('.m3u8')) return 'hls';
  if (path.endsWith('.mpd')) return 'dash';
  if (path.endsWith('.mp4')) return 'mp4';
  if (path.endsWith('.flv')) return 'flv';
  return 'auto';
}

bool _isStreamUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'http' || uri.scheme == 'https') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

BulkParseResult parseBulkLines(
  String text, {
  Iterable<String> existingUrls = const [],
  int cap = 100,
}) {
  final seen = existingUrls.map(bulkUrlKey).toSet();
  final lines = <BulkLine>[];
  var duplicates = 0, invalid = 0, capped = 0;
  String? pendingLabel;
  var pendingReferer = '', pendingOrigin = '', pendingUserAgent = '';
  void clearPending() {
    pendingLabel = null;
    pendingReferer = '';
    pendingOrigin = '';
    pendingUserAgent = '';
  }

  // "Copy for App" blocks (Label:/URL:/Referer:/Origin:) re-import (A-22).
  String? appLabel, appReferer, appOrigin;
  final rows = const LineSplitter().convert(text);
  for (var i = 0; i < rows.length; i++) {
    var row = rows[i].trim();
    if (row.isEmpty) {
      clearPending();
      continue;
    }
    final lower = row.toLowerCase();
    if (lower.startsWith('label:')) {
      appLabel = row.substring(6).trim();
      appReferer = null;
      appOrigin = null;
      continue;
    }
    if (lower.startsWith('referer:') || lower.startsWith('origin:')) {
      // Headers may follow the URL line in an App block; attach to the
      // most recent line when there is one, else keep for the next URL.
      final isReferer = lower.startsWith('referer:');
      final value = row.substring(isReferer ? 8 : 7).trim();
      if (lines.isNotEmpty && appLabel != null) {
        final last = lines.removeLast();
        lines.add(BulkLine(last.label, last.url, last.type,
            referer: isReferer ? value : last.referer,
            origin: isReferer ? last.origin : value,
            userAgent: last.userAgent));
      } else if (isReferer) {
        appReferer = value;
      } else {
        appOrigin = value;
      }
      continue;
    }
    if (lower.startsWith('url:')) {
      row = row.substring(4).trim();
      pendingLabel = appLabel;
      pendingReferer = appReferer ?? '';
      pendingOrigin = appOrigin ?? '';
      // Keep appLabel set so trailing Referer:/Origin: attach above.
    } else if (row == '#EXTM3U') {
      clearPending();
      continue;
    } else if (row.startsWith('#EXTINF')) {
      final comma = row.lastIndexOf(',');
      clearPending();
      pendingLabel = comma >= 0 ? row.substring(comma + 1).trim() : null;
      continue;
    } else if (row.startsWith('#EXTVLCOPT:')) {
      // A-12: keep per-line headers instead of dropping them.
      final opt = row.substring('#EXTVLCOPT:'.length).trim();
      final eq = opt.indexOf('=');
      if (eq > 0) {
        final key = opt.substring(0, eq).trim().toLowerCase();
        final value = opt.substring(eq + 1).trim();
        if (key == 'http-referrer' || key == 'http-referer') {
          pendingReferer = value;
        } else if (key == 'http-origin') {
          pendingOrigin = value;
        } else if (key == 'http-user-agent') {
          pendingUserAgent = value;
        }
      }
      continue;
    } else if (row.startsWith('#')) {
      // Any other comment breaks an EXTINF -> URL pairing (A-12).
      clearPending();
      continue;
    }
    String? label = pendingLabel;
    final referer = pendingReferer;
    final origin = pendingOrigin;
    final userAgent = pendingUserAgent;
    clearPending();
    if (row.contains('|')) {
      final parts = row.split('|');
      label = parts.first.trim();
      row = parts.sublist(1).join('|').trim();
    } else if (row.contains(' ') && !_isStreamUrl(row)) {
      final split = row.lastIndexOf(' ');
      final tail = row.substring(split + 1).trim();
      if (_isStreamUrl(tail)) {
        label = row.substring(0, split).trim();
        row = tail;
      }
    }
    if (!_isStreamUrl(row)) {
      invalid++;
      continue;
    }
    if (seen.contains(bulkUrlKey(row))) {
      duplicates++;
      continue;
    }
    if (lines.length >= cap) {
      capped++;
      continue;
    }
    seen.add(bulkUrlKey(row));
    lines.add(
      BulkLine(
        (label == null || label.isEmpty) ? 'Server ${lines.length + 1}' : label,
        row,
        streamTypeOf(row),
        referer: referer,
        origin: origin,
        userAgent: userAgent,
      ),
    );
  }
  return BulkParseResult(lines,
      duplicates: duplicates, invalid: invalid, capped: capped);
}

// #79 Detector filter/sort: DASH first, then quality hint, then type.
int qualityHint(String text) {
  // A-21: only a standalone quality token counts; digits inside an
  // id/token (e.g. /a7201234b/) must not rank the line as 720p.
  final value = text.toLowerCase();
  bool token(String t) =>
      RegExp('(^|[^a-z0-9])${RegExp.escape(t)}p?([^a-z0-9]|\$)')
          .hasMatch(value);
  if (token('2160') || token('4k')) return 2160;
  for (final q in [1440, 1080, 720, 576, 480, 360, 240]) {
    if (token('$q')) return q;
  }
  return 0;
}

int detectorRank(String type, String url) {
  final typeRank = switch (type.toLowerCase()) {
    'dash' => 0,
    'hls' => 1,
    'mp4' => 2,
    _ => 3,
  };
  return typeRank * 10000 - qualityHint(url);
}

List<T> sortDetected<T>(
  List<T> items, {
  required String Function(T) typeOf,
  required String Function(T) urlOf,
}) {
  // Stable: equal ranks keep their original order (A-21).
  final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])];
  indexed.sort((a, b) {
    final byRank = detectorRank(typeOf(a.$2), urlOf(a.$2))
        .compareTo(detectorRank(typeOf(b.$2), urlOf(b.$2)));
    return byRank != 0 ? byRank : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

// #80 Copy format presets.
enum CopyPreset { app, telegram, m3u }

String formatCopyPreset(
  CopyPreset preset, {
  required String label,
  required String url,
  String referer = '',
  String origin = '',
  String userAgent = '',
}) {
  final name = label.trim().isEmpty ? 'Stream' : label.trim();
  return switch (preset) {
    CopyPreset.app => [
      'Label: $name',
      'URL: $url',
      if (referer.isNotEmpty) 'Referer: $referer',
      if (origin.isNotEmpty) 'Origin: $origin',
    ].join('\n'),
    CopyPreset.telegram => '📺 $name\n$url',
    // A-9: carry headers as EXTVLCOPT so the M3U line still plays.
    CopyPreset.m3u => [
      '#EXTM3U',
      '#EXTINF:-1,$name',
      if (referer.isNotEmpty) '#EXTVLCOPT:http-referrer=$referer',
      if (origin.isNotEmpty) '#EXTVLCOPT:http-origin=$origin',
      if (userAgent.isNotEmpty) '#EXTVLCOPT:http-user-agent=$userAgent',
      url,
    ].join('\n'),
  };
}

// #85 Timezone converter label: Myanmar wall time + UTC, both shown.
String kickoffZoneLabel(DateTime utc) {
  String two(int v) => v.toString().padLeft(2, '0');
  final u = utc.toUtc();
  final mmt = u.add(const Duration(hours: 6, minutes: 30));
  String stamp(DateTime d) =>
      '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  return '${stamp(mmt)} MMT  ·  ${stamp(u)} UTC';
}

// #81 Auto-expire: a LIVE match far past kickoff is stale. Display-only
// helper — callers must not auto-mutate (owner keeps one stale match).
bool isStaleLive({
  required bool isLive,
  required bool isFinished,
  required DateTime? kickoff,
  required DateTime now,
  Duration grace = const Duration(hours: 4),
}) =>
    isLive &&
    !isFinished &&
    kickoff != null &&
    now.toUtc().isAfter(kickoff.toUtc().add(grace));

// #87 Broken logo checker (URL-shape part; load failure stays in the
// preview widget's errorBuilder).
String? logoProblem(String? raw) {
  final value = (raw ?? '').trim();
  if (value.isEmpty) return null; // A-24: no logo is normal
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
    return 'Invalid logo URL';
  }
  if (uri.scheme != 'https') return 'Logo is not HTTPS';
  return null;
}

// #90 Quota warning thresholds (Admin-only, compact).
enum QuotaLevel { ok, warn, critical }

QuotaLevel quotaLevel(num used, num limit) {
  if (limit <= 0) return QuotaLevel.ok;
  final ratio = used / limit;
  if (ratio >= 0.9) return QuotaLevel.critical;
  if (ratio >= 0.7) return QuotaLevel.warn;
  return QuotaLevel.ok;
}

/// A-16: mapped to the metric key the backend actually emits —
/// Cloudflare Worker `requests` over the last 24h vs the free-plan
/// 100,000/day ceiling. No KV-write metric exists, so none is claimed.
const quotaLimits = <String, int>{'requests': 100000};

// #25 Source status badge label from a raw status string.
String sourceBadgeLabel(String? status) =>
    switch ((status ?? '').toLowerCase()) {
      'ok' || 'healthy' || 'reachable' => 'OK',
      'partial' || 'stale' || 'slow' => 'Partial',
      'unavailable' || 'failed' || 'error' => 'Down',
      _ => 'Unknown',
    };

// #94 Backup export/import: JSON envelope, validated on the way back in.
// Stream keys are excluded unless the admin explicitly opts in.
String buildBackupJson({
  required List<Map<String, dynamic>> channels,
  required List<Map<String, dynamic>> matches,
  required DateTime exportedAt,
  bool includeSecrets = false,
  List<Map<String, dynamic>> channelLines = const [],
  List<Map<String, dynamic>> streamLinks = const [],
}) {
  Map<String, dynamic> clean(Map<String, dynamic> row) => {
    for (final e in row.entries)
      if (includeSecrets ||
          !const {
            'key_id',
            'key_data',
            'stream_url',
            'referer',
            'origin',
            'webview_url',
          }.contains(e.key))
        e.key: e.value,
  };
  return const JsonEncoder.withIndent('  ').convert({
    'format': 'nca-admin-backup',
    'version': 2,
    'exported_at': exportedAt.toUtc().toIso8601String(),
    // A-2: only claim secrets when line rows are actually included.
    'secrets_included':
        includeSecrets && (channelLines.isNotEmpty || streamLinks.isNotEmpty),
    'channels': [for (final c in channels) clean(c)],
    'matches': [for (final m in matches) clean(m)],
    'channel_lines': [for (final l in channelLines) clean(l)],
    'stream_links': [for (final l in streamLinks) clean(l)],
  });
}

typedef BackupData = ({
  List<Map<String, dynamic>> channels,
  List<Map<String, dynamic>> matches,
  List<Map<String, dynamic>> channelLines,
  List<Map<String, dynamic>> streamLinks,
});

/// Validated parse (A-4): version must be 1 or 2 and every field that
/// restore inserts is type/length checked here, so a hand-edited or
/// corrupt backup cannot push wrong-typed values into the database.
BackupData? parseBackupJson(String text) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is! Map || decoded['format'] != 'nca-admin-backup') {
      return null;
    }
    final version = decoded['version'];
    if (version != 1 && version != 2) return null;
    String? str(Object? v, int max) =>
        v is String && v.length <= max ? v : null;
    int? integer(Object? v) => v is num && v.isFinite ? v.toInt() : null;
    List<Map<String, dynamic>> rows(
      Object? value,
      Map<String, dynamic>? Function(Map row) sanitize,
    ) => value is List
        ? [
            for (final row in value)
              if (row is Map && sanitize(row) != null) sanitize(row)!,
          ]
        : const [];
    Map<String, dynamic>? channel(Map row) {
      final name = str(row['name'], 200);
      if (name == null || name.trim().isEmpty) return null;
      return {
        'id': str(row['id'], 64),
        'name': name,
        'category': str(row['category'], 120) ?? 'General TV',
        'image_url': str(row['image_url'], 2048),
        'sort_order': integer(row['sort_order']) ?? 0,
        'is_active': row['is_active'] is bool ? row['is_active'] : false,
      };
    }

    Map<String, dynamic>? match(Map row) {
      final home = str(row['home_team'], 200);
      final away = str(row['away_team'], 200);
      if (home == null || away == null) return null;
      final kickoff = str(row['kickoff_at'], 64);
      return {
        'id': str(row['id'], 64),
        'league': str(row['league'], 200) ?? 'Football',
        'home_team': home,
        'away_team': away,
        'home_logo_url': str(row['home_logo_url'], 2048),
        'away_logo_url': str(row['away_logo_url'], 2048),
        'kickoff_at': kickoff != null && DateTime.tryParse(kickoff) != null
            ? kickoff
            : null,
        'sort_order': integer(row['sort_order']) ?? 0,
        'is_featured': row['is_featured'] is bool
            ? row['is_featured']
            : false,
      };
    }

    Map<String, dynamic>? line(Map row, String parentKey) {
      final url = str(row['stream_url'], 4096);
      if (url == null || !_isStreamUrl(url)) return null;
      return {
        'id': str(row['id'], 64),
        parentKey: str(row[parentKey], 64),
        'label': str(row['label'], 200) ?? 'Server 1',
        'stream_url': url,
        'stream_type': str(row['stream_type'], 32) ?? streamTypeOf(url),
        'referer': str(row['referer'], 2048),
        'origin': str(row['origin'], 2048),
        'key_id': str(row['key_id'], 128),
        'key_data': str(row['key_data'], 128),
        'sort_order': integer(row['sort_order']) ?? 0,
      };
    }

    return (
      channels: rows(decoded['channels'], channel),
      matches: rows(decoded['matches'], match),
      channelLines: rows(
        decoded['channel_lines'],
        (row) => line(row, 'channel_id'),
      ),
      streamLinks: rows(
        decoded['stream_links'],
        (row) => line(row, 'match_id'),
      ),
    );
  } catch (error, stack) {
    logCaughtError('admin improvements', error, stack);
    return null;
  }
}

// #24 Compact dashboard summary (one line, never a Counts card).
String dashboardSummaryLine({
  required int todayMatches,
  required int liveMatches,
  required int brokenLines,
}) => 'Today $todayMatches · Live $liveMatches · Broken channel lines $brokenLines';
