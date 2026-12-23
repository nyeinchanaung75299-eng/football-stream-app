import 'package:intl/intl.dart';

import 'channel_match_search.dart' show burmeseTeamAliases;
import 'myanmar_time.dart';

typedef SourceMatch = Map<String, dynamic>;

DateTime? sourceMatchKickoff(SourceMatch match) =>
    DateTime.tryParse(match['match_time']?.toString() ?? '');

DateTime? _repositoryCivilDate(SourceMatch match) {
  final raw = match['source_civil_date']?.toString() ?? '';
  if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw)) return null;
  final date = DateTime.tryParse(raw);
  if (date == null || date.toIso8601String().substring(0, 10) != raw) {
    return null;
  }
  return date;
}

String? sourceMatchScheduleLabel(SourceMatch match, String source) {
  if (sourceMatchKickoff(match) != null) return null;
  if (source.toLowerCase() == 'repository') {
    final date = _repositoryCivilDate(match);
    final raw = match['source_time']?.toString().trim() ?? '';
    final clock = RegExp(r'\b(0?[1-9]|1[0-2]):([0-5]\d)\s*([AP]M)$',
        caseSensitive: false).firstMatch(raw);
    if (date == null) return null;
    final day = DateFormat('d MMM').format(date);
    if (clock != null) {
      return '$day · ${int.parse(clock[1]!)}:${clock[2]} ${clock[3]!.toUpperCase()}';
    }
    final wallClock = RegExp(r'^(?:[01]?\d|2[0-3]):[0-5]\d(?::[0-5]\d)?$');
    return wallClock.hasMatch(raw) ? '$day · $raw' : day;
  }
  if (source.toLowerCase() != 'fawa') return null;
  // FaWa supplies an explicitly labelled GMT+1 clock converted by the API.
  final label = match['time_label']?.toString().trim() ?? '';
  if (label.isEmpty) return null;
  if (match['source_timezone']?.toString().toUpperCase() != 'GMT+1') {
    return 'Time unverified';
  }
  final clock = RegExp(
    r'(\d{1,2}:\d{2}\s*(?:AM|PM)\s*MMT(?:\s*\(\+1 day\))?)\s*$',
    caseSensitive: false,
  ).firstMatch(label);
  return clock?.group(1) ?? 'Time unverified';
}

bool viewerMatchIsFinished(Map<String, dynamic> match) {
  const terminal = {
    'FT', 'AET', 'PEN', 'FINISHED', 'ENDED', 'FULL TIME',
    'COMPLETED', 'AWD', 'WO', 'CANC', 'ABD',
  };
  return match['is_finished'] == true ||
      [match['match_status'], match['status_short'], match['status']]
          .any((status) => terminal.contains(status?.toString().trim().toUpperCase()));
}

List<SourceMatch> sourceMatchAnchors(SourceMatch match, String source) {
  final raw = match['anchors'];
  if (raw is List) {
    final anchors = raw
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .where(
          (row) =>
              (row['room_num']?.toString().trim().isNotEmpty ?? false) ||
              (row['page_url']?.toString().trim().isNotEmpty ?? false),
        )
        .toList();
    if (anchors.isNotEmpty) return anchors;
  }
  // Soco/YYZB schedule IDs identify fixtures, not streamer rooms.
  if (source == 'soco' || source == 'yyzb' || source == 'arena') {
    return const [];
  }
  final room = (match['source_id'] ?? match['schedule_id'] ?? '')
      .toString()
      .trim();
  final page = match['page_url']?.toString().trim() ?? '';
  if (room.isEmpty && page.isEmpty) return const [];
  return [
    {'room_num': room, 'page_url': page},
  ];
}

int compareSourceMatches(
  SourceMatch a,
  SourceMatch b, {
  required bool Function(SourceMatch) isLive,
}) {
  // Always use kickoff time first. Hot/live flags do not belong ahead of
  // earlier matches; otherwise a 02:30 hot fixture jumps above 00:30 fixtures.
  if (a['source'] == 'fawa' && b['source'] == 'fawa') {
    final am = (a['schedule_minutes'] as num?)?.toInt() ?? 99999,
        bm = (b['schedule_minutes'] as num?)?.toInt() ?? 99999;
    if (am != bm) return am.compareTo(bm);
  }
  final at = sourceMatchKickoff(a), bt = sourceMatchKickoff(b);
  if (at != null && bt != null) {
    final time = at.compareTo(bt);
    if (time != 0) return time;
  } else if (at != null) {
    return -1;
  } else if (bt != null) {
    return 1;
  }
  // Only break a same-time tie with genuine live status and featured flags.
  final aLive = isLive(a), bLive = isLive(b);
  if (aLive != bLive) return aLive ? -1 : 1;
  final aHot = a['hot'] == true, bHot = b['hot'] == true;
  if (aHot != bHot) return aHot ? -1 : 1;
  // Stable tie-breaking keeps simultaneous kickoffs from moving on refresh.
  return (a['source_id'] ?? a['schedule_id'] ?? a['home_team'] ?? '')
      .toString()
      .compareTo(
        (b['source_id'] ?? b['schedule_id'] ?? b['home_team'] ?? '').toString(),
      );
}

List<SourceMatch> filterSourceMatches(
  List<SourceMatch> matches, {
  required bool todayOnly,
  bool streamsOnly = false,
  String source = 'soco',
  String query = '',
  String? league,
  DateTime? now,
}) {
  final today = myanmarTime(now ?? DateTime.now());
  final terms = query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .toList();
  return matches.where((match) {
    // Apply the room policy to older local/mirror catalogs as well as fresh
    // API data. A fixture ID is never evidence that a stream room exists.
    if (source == 'yyzb' && sourceMatchAnchors(match, source).isEmpty) {
      return false;
    }
    if (streamsOnly && sourceMatchAnchors(match, source).isEmpty) return false;
    if (todayOnly) {
      final instant = sourceMatchKickoff(match);
      final kickoff = instant != null
          ? myanmarTime(instant)
          : source == 'repository' ? _repositoryCivilDate(match) : null;
      if (kickoff == null ||
          kickoff.year != today.year ||
          kickoff.month != today.month ||
          kickoff.day != today.day) {
        return false;
      }
    }
    if (league != null && match['league']?.toString() != league) return false;
    if (terms.isEmpty) return true; // V3-21: no text join/lowercase
    // V34/V27: search more fields (incl. original-script names and event
    // titles), accept non-string values, and share the Burmese alias table
    // with channel search instead of Tottenham-only.
    final text = [
      match['league'],
      match['home_team'],
      match['away_team'],
      match['original_league'],
      match['original_home_team'],
      match['original_away_team'],
      match['event_title'],
      match['title'],
      if ([match['home_team'], match['away_team']].any(
        (name) => name?.toString().toLowerCase().contains('tottenham') ?? false,
      ))
        'Spurs စပါး',
    ].where((value) => value != null).join(' ').toLowerCase();
    return terms.every((term) {
      if (text.contains(term)) return true;
      final alias = burmeseTeamAliases[term];
      if (alias != null && text.contains(alias)) return true;
      if (term == 'spurs' && text.contains('tottenham')) return true;
      return false;
    });
  }).toList();
}

List<String> sourceMatchLeagues(List<SourceMatch> matches) {
  final leagues = matches
      .map((match) => match['league']?.toString().trim() ?? '')
      .where((league) => league.isNotEmpty)
      .toSet()
      .toList();
  leagues.sort((a, b) {
    bool premier(String value) => const {
      'english premier league',
      'premier league',
    }.contains(value.toLowerCase());
    final aPremier = premier(a);
    final bPremier = premier(b);
    if (aPremier != bPremier) return aPremier ? -1 : 1;
    return a.toLowerCase().compareTo(b.toLowerCase());
  });
  return leagues;
}
