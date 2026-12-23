/// Pure, local-first helpers for Viewer improvements (B1/F1-F5).
/// No network, no Vercel/KV cost: everything derives from data already
/// on the device.
library;

/// B1#11 kickoff countdown, e.g. "2h 15m" / "45m" / "3d 2h".
String? kickoffCountdown(DateTime? kickoff, DateTime now) {
  if (kickoff == null) return null;
  final diff = kickoff.difference(now);
  if (diff.isNegative) return null;
  if (diff.inDays >= 1) return '${diff.inDays}d ${diff.inHours % 24}h';
  if (diff.inHours >= 1) return '${diff.inHours}h ${diff.inMinutes % 60}m';
  if (diff.inMinutes >= 1) return '${diff.inMinutes}m';
  return '<1m';
}

/// F2#47 friendly Myanmar-time kickoff label. [kickoffMmt] is Myanmar
/// wall time (see myanmarTime); [nowMmt] likewise.
String friendlyKickoffLabel(
  DateTime kickoffMmt,
  DateTime nowMmt, {
  required bool burmese,
}) {
  final day = DateTime(kickoffMmt.year, kickoffMmt.month, kickoffMmt.day);
  final today = DateTime(nowMmt.year, nowMmt.month, nowMmt.day);
  final delta = day.difference(today).inDays;
  final h24 = kickoffMmt.hour;
  final hour12 = h24 % 12 == 0 ? 12 : h24 % 12;
  final minute = kickoffMmt.minute.toString().padLeft(2, '0');
  final time = '$hour12:$minute ${h24 < 12 ? 'AM' : 'PM'}';
  if (!burmese) {
    return switch (delta) {
      0 => 'Today $time',
      1 => 'Tomorrow $time',
      _ => '${kickoffMmt.day}/${kickoffMmt.month} $time',
    };
  }
  final part = h24 < 12
      ? 'မနက်'
      : h24 < 17
      ? 'နေ့လယ်'
      : 'ည';
  return switch (delta) {
    0 => 'ဒီနေ့ $part $time',
    1 => 'မနက်ဖြန် $part $time',
    _ => '${kickoffMmt.day}/${kickoffMmt.month} $part $time',
  };
}

/// F2#46 Myanmar weekday names (Mon=1).
String myanmarWeekday(int weekday) => switch (weekday) {
  1 => 'တနင်္လာ',
  2 => 'အင်္ဂါ',
  3 => 'ဗုဒ္ဓဟူး',
  4 => 'ကြာသပတေး',
  5 => 'သောကြာ',
  6 => 'စနေ',
  _ => 'တနင်္ဂနွေ',
};

/// F2#53 initials placeholder for a team/channel with no logo.
String nameInitials(String name) {
  final words = name
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.isEmpty) return '?';
  if (words.length == 1) {
    return words.first
        .substring(0, words.first.length.clamp(0, 2))
        .toUpperCase();
  }
  return (words[0][0] + words[1][0]).toUpperCase();
}

/// F1#44 line tags: HD/SD + commentary language + transport, from the
/// label/resolution already present (no extra fetch).
List<String> lineTags({
  required String label,
  required String resolution,
  required String streamType,
}) {
  final tags = <String>[];
  final height = int.tryParse(
    RegExp(r'(\d{3,4})').firstMatch(resolution)?.group(1) ?? '',
  );
  if (height != null && height >= 720) {
    tags.add('HD');
  } else if (height != null && height > 0) {
    tags.add('SD');
  } else if (RegExp(r'\bhd\b|1080|720', caseSensitive: false).hasMatch(label)) {
    tags.add('HD');
  }
  final lower = label.toLowerCase();
  if (lower.contains('myanmar') ||
      lower.contains('burmese') ||
      label.contains('မြန်မာ')) {
    tags.add('MM');
  } else if (lower.contains('english') || RegExp(r'\beng?\b').hasMatch(lower)) {
    tags.add('EN');
  }
  final type = streamType.trim().toUpperCase();
  if (type.isNotEmpty && type != 'AUTO') tags.add(type);
  return tags;
}

/// B1#3/F3#60 rank playback lines: healthy first, then (data-saver or
/// Wi-Fi-only-HD on metered) lower resolution, else ~720p sweet spot.
/// Stable: original order breaks ties. No probing network traffic.
int compareLineQuality(
  Map<String, dynamic> a,
  Map<String, dynamic> b, {
  required bool preferLowData,
}) {
  int health(Map<String, dynamic> r) =>
      switch ((r['healthStatus'] ?? r['health_status'] ?? 'unknown')
          .toString()) {
        'healthy' => 0,
        'unknown' => 1,
        'slow' => 2,
        _ => 3,
      };
  int typeRank(Map<String, dynamic> r) =>
      switch ((r['streamType'] ?? r['stream_type'] ?? 'auto')
          .toString()
          .toLowerCase()) {
        'hls' || 'm3u8' => 0,
        'dash' || 'mpd' => 1,
        'mp4' => 2,
        'flv' => 9,
        _ => 4,
      };
  int height(Map<String, dynamic> r) =>
      int.tryParse(
        RegExp(r'(\d{3,4})')
                .firstMatch((r['resolution'] ?? '').toString())
                ?.group(1) ??
            '',
      ) ??
      0;
  final h = health(a).compareTo(health(b));
  if (h != 0) return h;
  final t = typeRank(a).compareTo(typeRank(b));
  if (t != 0) return t;
  final ha = height(a), hb = height(b);
  if (preferLowData) {
    // Unknown height treated as mid; prefer the smallest known.
    final ea = ha == 0 ? 480 : ha, eb = hb == 0 ? 480 : hb;
    return ea.compareTo(eb);
  }
  int dist(int v) => v == 0 ? 360 : (v - 720).abs();
  return dist(ha).compareTo(dist(hb));
}

List<Map<String, dynamic>> rankLines(
  List<Map<String, dynamic>> lines, {
  required bool preferLowData,
}) {
  final indexed = lines.asMap().entries.toList()
    ..sort((x, y) {
      final c = compareLineQuality(
        x.value,
        y.value,
        preferLowData: preferLowData,
      );
      return c != 0 ? c : x.key.compareTo(y.key);
    });
  return [for (final e in indexed) e.value];
}

/// F3#59 rough data estimate (MB) for [seconds] at [height]p.
/// Conservative typical bitrates; labelled as an estimate in UI.
double estimateDataMb({required int seconds, required int height}) {
  final mbps = switch (height) {
    >= 1080 => 5.0,
    >= 720 => 2.5,
    >= 480 => 1.2,
    >= 360 => 0.7,
    > 0 => 0.4,
    _ => 1.5,
  };
  return seconds * mbps / 8;
}

String formatDataMb(double mb) =>
    mb >= 1024 ? '${(mb / 1024).toStringAsFixed(2)} GB' : '${mb.round()} MB';

/// F2#50 highlight duration label from seconds/minutes fields if present.
String? durationLabel(Map<String, dynamic> row) {
  final raw = row['duration_seconds'] ?? row['duration'] ?? row['length'];
  final seconds = raw is num
      ? raw.toInt()
      : int.tryParse((raw ?? '').toString().trim());
  if (seconds == null || seconds <= 0) return null;
  final m = seconds ~/ 60, s = seconds % 60;
  return m > 0 ? '$m min' : '$s sec';
}

/// B1#10 score label only when the feed actually carries scores.
String? scoreLabel(Map<String, dynamic> row) {
  final home = row['home_score'] ?? row['homeScore'] ?? row['score_home'];
  final away = row['away_score'] ?? row['awayScore'] ?? row['score_away'];
  if (home == null || away == null) return null;
  final h = home.toString().trim(), a = away.toString().trim();
  if (h.isEmpty || a.isEmpty || h == 'null' || a == 'null') return null;
  return '$h - $a';
}

/// F4#73 quiet hours: [startHour, endHour) wrapping midnight.
bool inQuietHours(DateTime now, int startHour, int endHour) {
  if (startHour == endHour) return false;
  final h = now.hour;
  return startHour < endHour
      ? h >= startHour && h < endHour
      : h >= startHour || h < endHour;
}

/// F5#76/#16 share link: match id only, never a stream URL/token/key.
String matchShareText({
  required String title,
  required String? matchId,
  required String base,
}) {
  final cleanBase = base.replaceAll(RegExp(r'/+$'), '');
  final link = (matchId == null || matchId.isEmpty)
      ? cleanBase
      : '$cleanBase/?match=${Uri.encodeQueryComponent(matchId)}';
  return '$title\n$link';
}

/// F2#57 calendar (.ics) content for a kickoff; opened/shared locally,
/// the OS calendar owns the reminder (zero server load).
String matchIcs({
  required String title,
  required DateTime kickoffUtc,
  String? league,
  String? matchId,
}) {
  // V-18: RFC 5545 TEXT escaping + 75-octet line folding (UTF-8 aware).
  String esc(String v) => v
      .replaceAll('\\', '\\\\')
      .replaceAll(';', '\\;')
      .replaceAll(',', '\\,')
      .replaceAll('\r\n', '\\n')
      .replaceAll('\n', '\\n')
      .replaceAll('\r', '\\n');
  String fold(String line) {
    final out = StringBuffer();
    var col = 0;
    for (final rune in line.runes) {
      final ch = String.fromCharCode(rune);
      final bytes = ch.codeUnits.length > 1 || rune > 127
          ? (rune > 0xffff ? 4 : rune > 0x7ff ? 3 : 2)
          : 1;
      if (col + bytes > 73) {
        out.write('\r\n ');
        col = 1;
      }
      out.write(ch);
      col += bytes;
    }
    return out.toString();
  }
  String stamp(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}${t.month.toString().padLeft(2, '0')}${t.day.toString().padLeft(2, '0')}'
      'T${t.hour.toString().padLeft(2, '0')}${t.minute.toString().padLeft(2, '0')}00Z';
  final end = kickoffUtc.add(const Duration(hours: 2));
  final uid = (matchId == null || matchId.isEmpty)
      ? '${kickoffUtc.millisecondsSinceEpoch}-${title.hashCode}@nca'
      : '${esc(matchId)}@nca';
  final lines = <String>[
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//NCA//Viewer//EN',
    'BEGIN:VEVENT',
    'UID:$uid',
    'DTSTAMP:${stamp(DateTime.now().toUtc())}',
    'DTSTART:${stamp(kickoffUtc.toUtc())}',
    'DTEND:${stamp(end.toUtc())}',
    'SUMMARY:${esc(title)}',
    if (league != null && league.isNotEmpty) 'DESCRIPTION:${esc(league)}',
    'BEGIN:VALARM',
    'TRIGGER:-PT15M',
    'ACTION:DISPLAY',
    'END:VALARM',
    'END:VEVENT',
    'END:VCALENDAR',
  ];
  return '${lines.map(fold).join('\r\n')}\r\n';
}


/// Line height from a resolution label ("1080p", "720", ...); 0 unknown.
int lineHeight(Object? resolution) =>
    int.tryParse(
      RegExp(r'(\d{3,4})').firstMatch((resolution ?? '').toString())?.group(1) ??
          '',
    ) ??
    0;

/// Checklist 60: warn before HD on metered data (any tab, not just Live).
bool shouldWarnHdOnMetered({
  required bool warnEnabled,
  required bool metered,
  required Object? resolution,
}) => warnEnabled && metered && lineHeight(resolution) >= 720;

/// V-19 (partial remainder): apply one realtime `matches` UPDATE to the
/// already-loaded featured feed instead of refetching the whole feed.
/// Returns the new row list, or null when the change cannot be applied
/// locally (a newly-featured row we do not have yet) and the caller must
/// do its normal debounced refresh. Computed fields the realtime record
/// does not carry (stream_count, mirror stream_links, ...) are preserved
/// from the existing row; a row that stops being featured/published is
/// removed locally. No network, so no Vercel/KV cost.
List<Map<String, dynamic>>? applyRealtimeMatchUpdate(
  List<Map<String, dynamic>> rows,
  Map<String, dynamic> record,
) {
  final id = record['id']?.toString().trim() ?? '';
  if (id.isEmpty) return null;
  final index = rows.indexWhere((row) => row['id']?.toString() == id);
  final featured = record['is_featured'];
  final publishState = record['publish_state']?.toString().trim();
  final stillVisible = featured != false &&
      (publishState == null ||
          publishState.isEmpty ||
          publishState == 'published');
  if (index < 0) {
    // Not in the featured feed: only a row becoming visible needs a
    // refresh (we lack its computed stream fields); anything else is
    // irrelevant to this feed and must not trigger a refetch.
    return (featured == true && stillVisible) ? null : rows;
  }
  if (!stillVisible) {
    return [...rows]..removeAt(index);
  }
  final merged = Map<String, dynamic>.from(rows[index]);
  for (final entry in record.entries) {
    // Never let a partial realtime record erase computed/local fields.
    if (entry.value == null &&
        (entry.key == 'stream_count' ||
            entry.key == 'public_stream_count' ||
            entry.key == 'stream_links')) {
      continue;
    }
    merged[entry.key] = entry.value;
  }
  return [...rows]..[index] = merged;
}

/// V-24 (partial remainder): resume position to persist for a highlight,
/// or null to clear it. Finishing (within 15s of the end, or >=95%)
/// clears the saved position so the resume prompt does not reappear for
/// a completed highlight; positions under 10s are not worth resuming.
int? highlightResumeSeconds({
  required int positionSeconds,
  required int durationSeconds,
}) {
  if (positionSeconds < 10) return null;
  if (durationSeconds > 0 &&
      (positionSeconds >= durationSeconds - 15 ||
          positionSeconds * 100 >= durationSeconds * 95)) {
    return null;
  }
  return positionSeconds;
}

/// V-34 (partial remainder): a line must not be shared/opened in another
/// app when it needs headers, a ClearKey/license, a custom user-agent,
/// or carries a token (path segment or query parameter). Sharing only
/// the bare URL would either leak the token or hand the other app a
/// line that cannot play.
bool isProtectedShareLine(Map<String, dynamic> source, String url) {
  bool filled(String key) =>
      (source[key] ?? '').toString().trim().isNotEmpty;
  if (filled('referer') ||
      filled('origin') ||
      filled('userAgent') ||
      filled('user_agent') ||
      filled('keyId') ||
      filled('key_id') ||
      filled('keyData') ||
      filled('key_data') ||
      filled('clearkeyLicenseUrl') ||
      filled('clearkey_license_url') ||
      source['hasClearKey'] == true ||
      source['has_clearkey'] == true) {
    return true;
  }
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return true;
  if (uri.userInfo.isNotEmpty) return true;
  if (uri.pathSegments.contains('p')) return true;
  const tokenParams = {
    'token',
    'signature',
    'sig',
    'expires',
    'key',
    'auth',
    'access_token',
    'hdnts',
    'hdnea',
  };
  return uri.queryParameters.keys
      .any((key) => tokenParams.contains(key.toLowerCase()));
}

/// V-21 (partial remainder): private/reserved IP check on raw address
/// bytes (4 = IPv4, 16 = IPv6 incl. v4-mapped), used after DNS
/// resolution so a public hostname resolving to a private address
/// (DNS rebinding) is rejected before any fetch.
bool isPrivateIpBytes(List<int> bytes) {
  bool privateV4(int a, int b) =>
      a == 10 ||
      a == 127 ||
      (a == 172 && b >= 16 && b <= 31) ||
      (a == 192 && b == 168) ||
      (a == 169 && b == 254) ||
      (a == 100 && b >= 64 && b <= 127) ||
      (a == 192 && b == 0) ||
      (a == 198 && (b == 18 || b == 19)) ||
      a == 0 ||
      a >= 240;
  if (bytes.length == 4) return privateV4(bytes[0], bytes[1]);
  if (bytes.length != 16) return true;
  final allZero = bytes.every((b) => b == 0);
  if (allZero) return true; // ::
  final loopback = bytes.take(15).every((b) => b == 0) && bytes[15] == 1;
  if (loopback) return true; // ::1
  if ((bytes[0] & 0xfe) == 0xfc) return true; // fc00::/7 unique-local
  if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
    return true; // fe80::/10 link-local
  }
  if (bytes[0] == 0xff) return true; // multicast
  final v4Mapped = bytes.take(10).every((b) => b == 0) &&
      bytes[10] == 0xff &&
      bytes[11] == 0xff;
  if (v4Mapped) return privateV4(bytes[12], bytes[13]);
  return false;
}

/// V-25 (partial remainder): SharedPreferences keys for the release
/// notes cached from the update manifest, so What's New shows the
/// actual published notes instead of a hardcoded stale list.
const whatsNewNotesPrefsKey = 'nca_whats_new_notes';
const whatsNewVersionPrefsKey = 'nca_whats_new_version';
