/// A2-39: Myanmar/alias search. Normalisation strips zero-width
/// characters and punctuation so typed variants still match.
String normalizeSourceSearch(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'[\u200b\u200c\u200d\ufeff]'), '')
    .replaceAll(RegExp(r'[^a-z0-9\u1000-\u109f]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

const _teamAliases = <String, String>{
  'tottenham': 'spurs စပါး',
  'manchester united': 'man utd မန်ယူ မန်ချက်စတာ',
  'manchester city': 'man city မန်စီးတီး မန်ချက်စတာ',
  'arsenal': 'gunners အာဆင်နယ်',
  'liverpool': 'reds လီဗာပူး',
  'chelsea': 'blues ချယ်လ်ဆီး',
  'newcastle': 'နယူးကာဆယ်',
  'aston villa': 'villa အက်စတွန်ဗီလာ',
  'brighton': 'ဘရိုက်တန်',
  'west ham': 'hammers ဝက်စ်ဟမ်း',
  'everton': 'toffees အဲဗာတန်',
  'fulham': 'ဖူလ်ဟမ်',
  'wolverhampton': 'wolves ဝုဗ်',
  'brentford': 'ဘရန့်ဖို့ဒ်',
  'crystal palace': 'palace ခရစ္စတယ်ပဲလေ့စ်',
  'nottingham forest': 'forest နော်တင်ဟမ်ဖောရက်စ်',
  'bournemouth': 'ဘုန်းမောက်',
  'leicester': 'လက်စတာ',
  'leeds': 'လိဒ်',
  'sunderland': 'ဆန်းဒါးလန်း',
  'burnley': 'ဘန်လေ',
  'real madrid': 'ရီးယဲလ်မက်ဒရစ် ရီးယဲလ်',
  'barcelona': 'barca ဘာစီလိုနာ',
  'atletico': 'အက်သလက်တီကို',
  'bayern': 'ဘိုင်ယန်',
  'dortmund': 'ဒေါ့မွန်',
  'paris saint': 'psg ပီအက်စ်ဂျီ ပါရီ',
  'inter': 'အင်တာ',
  'milan': 'အေစီမီလန် မီလန်',
  'juventus': 'juve ဂျူဗင်တပ်စ်',
  'napoli': 'နာပိုလီ',
  'roma': 'ရိုးမား',
  'celtic': 'ဆဲလ်တစ်',
  'rangers': 'ရိန်းဂျား',
  'myanmar': 'မြန်မာ',
  'thailand': 'ထိုင်း',
  'vietnam': 'ဗီယက်နမ်',
  'indonesia': 'အင်ဒိုနီးရှား',
  'malaysia': 'မလေးရှား',
  'philippines': 'ဖိလစ်ပိုင်',
  'singapore': 'စင်ကာပူ',
};

bool sourceMatchMatchesQuery(Map<String, dynamic> match, String query) {
  final teams = [match['home_team'], 'vs', match['away_team']]
      .whereType<String>()
      .join(' ');
  final normalizedTeams = normalizeSourceSearch(teams);
  final text = normalizeSourceSearch([
    match['league'],
    match['competition'],
    match['home_team'],
    match['away_team'],
    match['source'],
    teams,
    for (final entry in _teamAliases.entries)
      if (normalizedTeams.contains(entry.key)) entry.value,
  ].whereType<String>().join(' '));
  final terms = normalizeSourceSearch(query)
      .split(' ')
      .where((term) => term.isNotEmpty);
  return terms.every(text.contains);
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
