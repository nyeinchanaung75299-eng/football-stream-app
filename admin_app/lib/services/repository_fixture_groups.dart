import 'dart:convert';

String _text(Object? value) => value?.toString().trim() ?? '';
String _key(Object? value) =>
    _text(value).toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

const _genericLeagues = {
  '',
  'football',
  'soccer',
  'livesports',
  'liveevent',
  'liveevents',
};

/// Group repeated rows for the same ordered teams, named competition and
/// schedule. Keep every original ID so publishing can import every line.
List<Map<String, dynamic>> groupRepositoryFixtures(
  List<Map<String, dynamic>> fixtures,
) {
  final groups = <String, Map<String, dynamic>>{};
  for (final fixture in fixtures) {
    final rawIds = fixture['repository_entry_ids'];
    final ids = rawIds is List
        ? rawIds.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
        : <String>[];
    if (ids.isEmpty) continue;
    final league = _key(fixture['league_name']);
    // The publish endpoint requires a named competition to reuse a match.
    final hasNamedLeague = !_genericLeagues.contains(
      league.replaceAll(RegExp(r'[^a-z0-9]'), ''),
    );
    final kickoff = DateTime.tryParse(_text(fixture['kickoff_at']))?.toUtc();
    final key = hasNamedLeague
        ? jsonEncode([
            league,
            _key(fixture['home_name']),
            _key(fixture['away_name']),
            if (kickoff != null)
              kickoff.toIso8601String()
            else ...[
              _key(fixture['source_civil_date']),
              _key(fixture['source_time']),
              _text(fixture['home_logo']),
              _text(fixture['away_logo']),
            ],
          ])
        : ids.first;
    final existing = groups[key];
    if (existing == null) {
      groups[key] = fixture;
      continue;
    }

    final rawExisting = existing['repository_entry_ids'];
    final existingIds = rawExisting is List
        ? rawExisting.map((e) => e.toString()).toList()
        : <String>[];
    if (existingIds.contains(ids.first)) continue;
    final entry = existing['repository_entry'] as Map;
    final addedEntry = fixture['repository_entry'] as Map;
    groups[key] = {
      ...existing,
      'repository_entry_ids': [...existingIds, ...ids],
      'repository_entry': {
        ...entry,
        'stream_count':
            ((entry['stream_count'] as num?) ?? 0) +
            ((addedEntry['stream_count'] as num?) ?? 0),
      },
    };
  }
  return groups.values.toList();
}
