bool sourceMatchMatchesQuery(Map<String, dynamic> match, String query) {
  final teams = [match['home_team'], 'vs', match['away_team']]
      .whereType<String>()
      .join(' ')
      .toLowerCase();
  final text = [
    match['league'],
    match['competition'],
    match['home_team'],
    match['away_team'],
    match['source'],
    teams,
    if (teams.contains('tottenham')) 'Spurs စပါး',
    if (teams.contains('manchester united')) 'Man Utd မန်ယူ',
    if (teams.contains('manchester city')) 'Man City မန်စီးတီး',
    if (teams.contains('arsenal')) 'အာဆင်နယ်',
    if (teams.contains('liverpool')) 'လီဗာပူး',
    if (teams.contains('chelsea')) 'ချယ်လ်ဆီး',
  ].whereType<String>().join(' ').toLowerCase();
  return query
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((term) => term.isNotEmpty)
      .every(text.contains);
}

int compareAdminSourceMatches(
    Map<String, dynamic> a, Map<String, dynamic> b, String source) {
  if (source == 'fawa') {
    final am = (a['schedule_minutes'] as num?)?.toInt() ?? 99999,
        bm = (b['schedule_minutes'] as num?)?.toInt() ?? 99999;
    if (am != bm) return am.compareTo(bm);
  }
  final at =
      DateTime.tryParse(a['match_time']?.toString() ?? '') ?? DateTime(9999);
  final bt =
      DateTime.tryParse(b['match_time']?.toString() ?? '') ?? DateTime(9999);
  final byTime = at.compareTo(bt);
  if (byTime != 0) return byTime;
  final byHome = (a['home_team'] ?? '')
      .toString()
      .toLowerCase()
      .compareTo((b['home_team'] ?? '').toString().toLowerCase());
  if (byHome != 0) return byHome;
  return (a['source_id'] ?? a['schedule_id'] ?? '')
      .toString()
      .compareTo((b['source_id'] ?? b['schedule_id'] ?? '').toString());
}
