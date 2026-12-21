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
  const BulkLine(this.label, this.url, this.type);
  final String label;
  final String url;
  final String type;
}

class BulkParseResult {
  const BulkParseResult(this.lines, this.skipped);
  final List<BulkLine> lines;
  final int skipped;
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
  final seen = existingUrls.map((u) => u.trim().toLowerCase()).toSet();
  final lines = <BulkLine>[];
  var skipped = 0;
  String? pendingLabel;
  for (final raw in const LineSplitter().convert(text)) {
    var row = raw.trim();
    if (row.isEmpty || row == '#EXTM3U') continue;
    if (row.startsWith('#EXTINF')) {
      final comma = row.lastIndexOf(',');
      pendingLabel = comma >= 0 ? row.substring(comma + 1).trim() : null;
      continue;
    }
    if (row.startsWith('#')) continue;
    String? label = pendingLabel;
    pendingLabel = null;
    if (row.contains('|')) {
      final parts = row.split('|');
      label = parts.first.trim();
      row = parts.sublist(1).join('|').trim();
    } else if (row.contains(' ') && !_isStreamUrl(row)) {
      // "Label <stream URL>" form: URL is the last token.
      final split = row.lastIndexOf(' ');
      final tail = row.substring(split + 1).trim();
      if (_isStreamUrl(tail)) {
        label = row.substring(0, split).trim();
        row = tail;
      }
    }
    if (!_isStreamUrl(row) ||
        seen.contains(row.toLowerCase()) ||
        lines.length >= cap) {
      skipped++;
      continue;
    }
    seen.add(row.toLowerCase());
    lines.add(
      BulkLine(
        (label == null || label.isEmpty) ? 'Server ${lines.length + 1}' : label,
        row,
        streamTypeOf(row),
      ),
    );
  }
  return BulkParseResult(lines, skipped);
}

// #79 Detector filter/sort: DASH first, then quality hint, then type.
int qualityHint(String text) {
  final value = text.toLowerCase();
  if (value.contains('2160') || value.contains('4k')) return 2160;
  for (final q in [1440, 1080, 720, 576, 480, 360, 240]) {
    if (value.contains('$q')) return q;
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
  final sorted = [...items];
  sorted.sort(
    (a, b) => detectorRank(
      typeOf(a),
      urlOf(a),
    ).compareTo(detectorRank(typeOf(b), urlOf(b))),
  );
  return sorted;
}

// #80 Copy format presets.
enum CopyPreset { app, telegram, m3u }

String formatCopyPreset(
  CopyPreset preset, {
  required String label,
  required String url,
  String referer = '',
  String origin = '',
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
    CopyPreset.m3u => '#EXTM3U\n#EXTINF:-1,$name\n$url',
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
  if (value.isEmpty) return 'No logo';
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

/// Known free-plan ceilings used only when a usage metric is present.
const quotaLimits = <String, int>{
  'kvWrites': 1000, // Cloudflare KV writes/day (free)
  'workerRequests': 100000, // Cloudflare Workers requests/day (free)
};

// #91 Source uptime sparkline: normalize 0..1 points to bar heights.
List<double> sparklineBars(List<num> points) {
  if (points.isEmpty) return const [];
  final max = points.reduce((a, b) => a > b ? a : b).toDouble();
  if (max <= 0) return List.filled(points.length, 0.0);
  return [for (final p in points) (p / max).clamp(0.0, 1.0).toDouble()];
}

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
}) {
  Map<String, dynamic> clean(Map<String, dynamic> row) => {
    for (final e in row.entries)
      if (includeSecrets ||
          !const {'key_id', 'key_data', 'stream_url'}.contains(e.key))
        e.key: e.value,
  };
  return const JsonEncoder.withIndent('  ').convert({
    'format': 'nca-admin-backup',
    'version': 1,
    'exported_at': exportedAt.toUtc().toIso8601String(),
    'secrets_included': includeSecrets,
    'channels': [for (final c in channels) clean(c)],
    'matches': [for (final m in matches) clean(m)],
  });
}

({List<Map<String, dynamic>> channels, List<Map<String, dynamic>> matches})?
parseBackupJson(String text) {
  try {
    final decoded = jsonDecode(text);
    if (decoded is! Map || decoded['format'] != 'nca-admin-backup') {
      return null;
    }
    List<Map<String, dynamic>> rows(Object? value) => value is List
        ? [
            for (final row in value)
              if (row is Map) Map<String, dynamic>.from(row),
          ]
        : const [];
    return (
      channels: rows(decoded['channels']),
      matches: rows(decoded['matches']),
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
}) => 'Today $todayMatches · Live $liveMatches · Broken lines $brokenLines';
