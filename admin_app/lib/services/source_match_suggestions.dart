import '../football_english.dart';

/// Whole-name aliases for clubs whose short and long forms both appear
/// across sources (Live match "Hull" vs Live 2 entry "Hull City",
/// "Liverpool FC" vs "Liverpool", "Tottenham" vs "Tottenham Hotspur").
/// Exact whole-string matches only: a generic City/United suffix strip
/// would collide Manchester City with Manchester United, so it is never
/// applied.
const _teamAliases = <String, String>{
  'hullcity': 'hull',
  'leicestercity': 'leicester',
  'stokecity': 'stoke',
  'swanseacity': 'swansea',
  'cardiffcity': 'cardiff',
  'norwichcity': 'norwich',
  'birminghamcity': 'birmingham',
  'coventrycity': 'coventry',
  'lincolncity': 'lincoln',
  'exetercity': 'exeter',
  'bradfordcity': 'bradford',
  'tottenham': 'tottenhamhotspur',
  'leeds': 'leedsunited',
  'newcastle': 'newcastleunited',
  'westham': 'westhamunited',
  'brighton': 'brightonhovealbion',
  'brightonandhovealbion': 'brightonhovealbion',
  'wolves': 'wolverhamptonwanderers',
  'wolverhampton': 'wolverhamptonwanderers',
  'mancity': 'manchestercity',
  'manunited': 'manchesterunited',
  'nottmforest': 'nottinghamforest',
  'sheffutd': 'sheffieldunited',
  'sheffwed': 'sheffieldwednesday',
  'qpr': 'queensparkrangers',
  'ipswich': 'ipswichtown',
  'luton': 'lutontown',
  'huddersfield': 'huddersfieldtown',
  'blackburn': 'blackburnrovers',
  'bolton': 'boltonwanderers',
  'preston': 'prestonnorthend',
};

String _team(String value) {
  final cleaned = englishKnownFootballName(value)
      .toLowerCase()
      .replaceAll(RegExp(r'\b(fc|cf|afc|sc)\b'), '')
      .replaceAll(RegExp(r'[^a-z0-9]'), '')
      .replaceAll('manutd', 'manchesterunited')
      .replaceAll('bayernmunchen', 'bayernmunich')
      .replaceAll('spurs', 'tottenhamhotspur');
  return _teamAliases[cleaned] ?? cleaned;
}

int destinationScore(Map<String, dynamic> source, Map<String, dynamic> target) {
  final sh = _team('${source['home_team'] ?? ''}'),
      sa = _team('${source['away_team'] ?? ''}');
  final th = _team('${target['home_team'] ?? ''}'),
      ta = _team('${target['away_team'] ?? ''}');
  if (sh.isEmpty || sa.isEmpty || sh != th || sa != ta) return 0;
  final st = DateTime.tryParse('${source['match_time'] ?? ''}'),
      tt = DateTime.tryParse('${target['kickoff_at'] ?? ''}');
  if (st != null && tt != null) {
    final gap = st.difference(tt).inMinutes.abs();
    if (gap > 120) return 0;
    return 300 - gap;
  }
  return 100; // Team-only suggestion still requires explicit confirmation.
}

List<Map<String, dynamic>> suggestDestinations(
  List<Map<String, dynamic>> rows,
  Map<String, dynamic>? source, {
  String? preferred,
}) {
  final result = [...rows];
  result.sort((a, b) {
    final byScore = source == null
        ? 0
        : destinationScore(source, b).compareTo(destinationScore(source, a));
    if (byScore != 0) return byScore;
    final ap = a['id'] == preferred, bp = b['id'] == preferred;
    if (ap != bp) return ap ? -1 : 1;
    return '${a['kickoff_at'] ?? ''}'.compareTo('${b['kickoff_at'] ?? ''}');
  });
  return result;
}
