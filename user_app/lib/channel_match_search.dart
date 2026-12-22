import 'search_fuzzy.dart';

String _words(Object? value) => (value ?? '').toString().toLowerCase()
    .replaceAllMapped(RegExp(r'([a-z])([0-9])'), (m) => '${m[1]} ${m[2]}')
    .replaceAll(RegExp(r'[^\p{L}\p{M}\p{N}]+', unicode: true), ' ')
    .replaceAll(RegExp(r'\s+'), ' ').trim();

String programmeSearchText(Map programme) =>
    '${programme['title'] ?? ''} ${programme['subtitle'] ?? ''} ${programme['description'] ?? ''}';

bool currentFootballProgramme(Map programme, {DateTime? now}) {
  if (programme['stream_ambiguous'] == true) return false;
  final body = _words(programmeSearchText(programme));
  if (RegExp(r'\b(replay|highlights?|recap|preview|repeat|classic|magazine|review|aflw?|australian rules|aussie rules|american football|nfl|nba|hockey|rugby|cricket|tennis|basketball|motorsport|esports|formula 1)\b').hasMatch(body)) return false;
  final versus = RegExp(r'\b(vs|v|versus)\b').hasMatch(body);
  final hosted = RegExp(r'\blive\b').hasMatch(body) &&
      RegExp(r'\b(soccer|premier league|la liga|bundesliga|serie a|ligue 1|champions league)\b').hasMatch(body) &&
      RegExp(r'\b(host|hosts|hosting|face|faces|take on|takes on)\b').hasMatch(body);
  final labelledFixture = RegExp(r'\b(soccer|football|serie a|premier league|la liga|bundesliga|ligue 1|champions league)\b').hasMatch(body) &&
      RegExp(r'\w\s*[-–—]\s*\w').hasMatch(programmeSearchText(programme));
  if (!versus && !hosted && !labelledFixture) return false;
  final startMs = programme['start'];
  if (startMs is! num) return false;
  final start = DateTime.fromMillisecondsSinceEpoch(startMs.toInt(), isUtc: true);
  final endMs = programme['end'];
  final end = endMs is num ? DateTime.fromMillisecondsSinceEpoch(endMs.toInt(), isUtc: true) : start.add(const Duration(hours: 3));
  final current = (now ?? DateTime.now()).toUtc();
  return end.isAfter(current) && !start.isAfter(current.add(const Duration(days: 8)));
}

List<String> _aliases(Object? team) {
  final name = _words(team);
  final short = name.replaceFirst(RegExp(r'^(?:ssc|acf|afc|fc|ac|sc|cf|cd|rc) '), '')
      .replaceFirst(RegExp(r' (?:fc|afc|cf|sc|football club)$'), '');
  const known = <String, List<String>>{
    'tottenham hotspur': ['tottenham', 'spurs'], 'ssc napoli': ['napoli', 'naples'],
    'napoli': ['naples'], 'manchester city': ['man city'],
    'manchester united': ['man united', 'man utd'],
    'inter milan': ['inter'], 'inter': ['inter milan'], 'ac milan': ['milan'],
    'newcastle united': ['newcastle'], 'athletic club': ['athletic bilbao'],
  };
  return {name, short, ...?known[name]}.where((s) => s.length >= 3).toList()
    ..sort((a, b) => b.length.compareTo(a.length));
}

bool programmeCoversMatch(Map programme, Map match, {DateTime? now}) {
  if (!currentFootballProgramme(programme, now: now)) return false;
  final kickoff = DateTime.tryParse('${match['kickoff_at'] ?? ''}');
  if (kickoff == null) return false;
  final start = DateTime.fromMillisecondsSinceEpoch((programme['start'] as num).toInt(), isUtc: true);
  final gap = start.difference(kickoff.toUtc()).inMinutes;
  if (gap < -90 || gap > 75) return false;
  final body = ' ${_words(programmeSearchText(programme))} ';
  // Mask the longest home-team name before finding the away team, so the
  // word Milan inside Inter Milan cannot also satisfy AC Milan.
  for (final home in _aliases(match['home_team'])) {
    final needle = ' $home ';
    final index = body.indexOf(needle);
    if (index < 0) continue;
    final remaining = body.replaceRange(index, index + needle.length, ' ');
    return _aliases(match['away_team']).any((away) => remaining.contains(' $away '));
  }
  return false;
}

/// Viewer-8: Burmese aliases for common teams (transliterations Myanmar
/// users actually type). Keys are normalized with [_words] semantics.
const burmeseTeamAliases = <String, String>{
  'စပါး': 'tottenham',
  'အာဆင်နယ်': 'arsenal',
  'ချဲလ်ဆီး': 'chelsea',
  'လီဗာပူး': 'liverpool',
  'မန်စီးတီး': 'manchester city',
  'မန်ယူ': 'manchester united',
  'မန်ချက်စတာ': 'manchester',
  'ရီးရဲလ်': 'real madrid',
  'ဘာစီလိုနာ': 'barcelona',
  'ဘိုင်ယန်': 'bayern',
  'ပီအက်စ်ဂျီ': 'paris saint germain',
  'အင်တာ': 'inter',
  'မီလန်': 'milan',
  'ဂျူဗင်တပ်': 'juventus',
  'နယူးကာဆယ်': 'newcastle',
  'မြန်မာ': 'myanmar',
  'ရန်ကုန်': 'yangon',
  'ပရီးမီးယားလိဂ်': 'premier league',
  'ချန်ပီယံလိဂ်': 'champions league',
};

bool channelMatchesProgrammeQuery(Map channel, List<Map<String, dynamic>> programmes, String query) {
  // Voice mishearings typed/heard as-is ("bay in", "bn sports") resolve
  // through the same aliases voice search uses.
  final original = _words(expandVoiceAliases(query));
  if (original.isEmpty) return true;
  final terms = original.split(' ');
  final expanded = terms.map((term) {
    if (term == 'spurs') return 'tottenham';
    return burmeseTeamAliases[term] ?? term;
  }).toList();
  final metadata = _words('${channel['name'] ?? ''} ${channel['category'] ?? ''}');
  // V27: word-boundary/prefix matching, not raw substring ('inter' must
  // not match 'winter'); prefixes still allow partial typing.
  bool termMatches(String text, String term) {
    final padded = ' $text ';
    return padded.contains(' $term ') || padded.contains(' $term');
  }

  bool matches(String text) =>
      terms.every((term) => termMatches(text, term)) ||
      expanded.every((term) => termMatches(text, term));
  if (matches(metadata) ||
      programmes.any((p) => matches('$metadata ${_words(programmeSearchText(p))}'))) {
    return true;
  }
  // Nearest channel name for a misheard query that alias expansion did
  // not already fix. Metadata only: programme text is too broad and
  // would fuzzy-match half the guide.
  return fuzzySearchScore(original, metadata) >= fuzzySearchThreshold;
}
