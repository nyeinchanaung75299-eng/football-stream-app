const pickBigMatchProviders = <String, String>{
  'cola': 'ColaTV',
  'repository': 'Repository Match',
  'combat': 'Combat Sports',
};

bool isPickBigMatchProvider(String provider) =>
    pickBigMatchProviders.containsKey(provider);

/// Parse a server-supplied provider map, falling back to the bundled
/// defaults for anything missing/invalid (A-93). Lets providers be
/// added/renamed server-side without an APK release.
Map<String, String> bigMatchProvidersFrom(Object? raw) {
  if (raw is! Map) return pickBigMatchProviders;
  final parsed = <String, String>{};
  for (final e in raw.entries) {
    final key = e.key.toString().trim().toLowerCase();
    final label = e.value.toString().trim();
    if (key.isNotEmpty && label.isNotEmpty && label != 'null') {
      parsed[key] = label;
    }
  }
  return parsed.isEmpty ? pickBigMatchProviders : parsed;
}
