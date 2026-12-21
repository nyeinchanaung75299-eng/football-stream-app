/// Fuzzy matching for voice-search transcripts.
///
/// The system recognizer regularly mishears English team/channel names
/// spoken with a Myanmar accent ("Chelsea" -> "chao sea", "beIN" ->
/// "bay in"). Exact substring search then finds nothing, which reads as
/// "voice search is broken". This file maps known mishearings through
/// aliases and scores the rest against real candidate names so the
/// nearest match wins instead of the raw transcript.
///
/// Pure Dart on purpose: voice search, match search and channel search
/// all share it, and it is unit-testable without a recognizer.
library;

/// Lowercase, punctuation to spaces, collapse whitespace. Digits stay
/// attached ("bein1" -> "bein1"); callers that split letter/digit
/// boundaries do so themselves.
String normalizeSearchText(String? value) => (value ?? '')
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9\u1000-\u109f]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Heard phrase -> canonical search query. Longest phrases first when
/// applying, so "man you" beats a bare "man" rule (there is none).
const voiceAliases = <String, String>{
  // beIN is the channel users ask for most and the recognizer almost
  // never returns it spelled that way.
  'be in': 'bein',
  'bay in': 'bein',
  'bee in': 'bein',
  'b in': 'bein',
  'bn': 'bein',
  'bein': 'bein',
  'be in sports': 'bein sports',
  'bay in sports': 'bein sports',
  'bn sports': 'bein sports',
  // Clubs whose spoken form splits or merges words.
  'man you': 'manchester united',
  'man u': 'manchester united',
  'man united': 'manchester united',
  'man utd': 'manchester united',
  'man city': 'manchester city',
  'liver pool': 'liverpool',
  'chel sea': 'chelsea',
  'new castle': 'newcastle',
  'totten ham': 'tottenham',
  'spurs': 'tottenham',
  'barca': 'barcelona',
  'barca lona': 'barcelona',
  'real mad red': 'real madrid',
  'psg': 'paris saint germain',
  'paris saint german': 'paris saint germain',
  'bayern munich': 'bayern',
  'dort mund': 'dortmund',
  'atletico mad red': 'atletico madrid',
  'inter milan': 'inter',
  'ac milan': 'milan',
  'west ham united': 'west ham',
  'a ston villa': 'aston villa',
};

/// Applies [voiceAliases] to a normalized transcript. A whole-phrase
/// alias wins; otherwise alias phrases inside the transcript are
/// replaced longest-first ("bay in sports 1" -> "bein sports 1").
String expandVoiceAliases(String heard) {
  final text = normalizeSearchText(heard);
  if (text.isEmpty) return text;
  final whole = voiceAliases[text];
  if (whole != null) return whole;
  var result = ' $text ';
  final phrases = voiceAliases.keys.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final phrase in phrases) {
    if (phrase == text) continue;
    result = result.replaceAll(' $phrase ', ' ${voiceAliases[phrase]} ');
  }
  return result.trim().replaceAll(RegExp(r'\s+'), ' ');
}

int _editDistance(String a, String b) {
  if (a == b) return 0;
  if (a.isEmpty) return b.length;
  if (b.isEmpty) return a.length;
  var previous = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final current = <int>[i];
    for (var j = 1; j <= b.length; j++) {
      final cost = a[i - 1] == b[j - 1] ? 0 : 1;
      var best = previous[j] + 1;
      if (current[j - 1] + 1 < best) best = current[j - 1] + 1;
      if (previous[j - 1] + cost < best) best = previous[j - 1] + cost;
      current.add(best);
    }
    previous = current;
  }
  return previous[b.length];
}

/// Similarity 0..1 between a heard transcript and a candidate name.
/// Space-insensitive ("chao sea" vs "Chelsea"), token-aware (every
/// heard token near some candidate token), and prefix-friendly
/// ("arsen" vs "Arsenal"). Exact/alias-expanded equality scores 1.
double fuzzySearchScore(String heard, String candidate) {
  final h = expandVoiceAliases(heard);
  final c = normalizeSearchText(candidate);
  if (h.isEmpty || c.isEmpty) return 0;
  if (h == c) return 1;
  final hFlat = h.replaceAll(' ', '');
  final cFlat = c.replaceAll(' ', '');
  if (hFlat == cFlat) return 0.98;
  if (cFlat.startsWith(hFlat) && hFlat.length >= 3) return 0.9;
  if (hFlat.startsWith(cFlat) && cFlat.length >= 3) return 0.88;

  final flatDistance = _editDistance(hFlat, cFlat);
  final flatScore =
      1 -
      flatDistance /
          (hFlat.length > cFlat.length ? hFlat.length : cFlat.length);

  // Token score: average best match per heard token. Guards against a
  // long candidate ("beIN Sports Premium 3") diluting a short query.
  final hTokens = h.split(' ');
  final cTokens = c.split(' ');
  var tokenTotal = 0.0;
  for (final token in hTokens) {
    var best = 0.0;
    for (final candidateToken in cTokens) {
      if (token == candidateToken) {
        best = 1;
        break;
      }
      if (candidateToken.startsWith(token) && token.length >= 3) {
        if (best < 0.9) best = 0.9;
        continue;
      }
      // "inter" inside "winter" is a substring accident, not a
      // mishearing: never let it score as a near match.
      if (candidateToken.contains(token)) continue;
      final d = _editDistance(token, candidateToken);
      final s =
          1 -
          d /
              (token.length > candidateToken.length
                  ? token.length
                  : candidateToken.length);
      if (s > best) best = s;
    }
    tokenTotal += best;
  }
  final tokenScore = tokenTotal / hTokens.length;
  var score = flatScore > tokenScore ? flatScore : tokenScore;
  // A different number is a different channel: "channel 200" must not
  // fuzzy-match "Channel 1", nor "bein sports 1" match beIN Sports 2.
  final heardDigits =
      RegExp(r'\d+').allMatches(h).map((m) => m.group(0)).toSet();
  final candidateDigits =
      RegExp(r'\d+').allMatches(c).map((m) => m.group(0)).toSet();
  if (heardDigits.isNotEmpty &&
      candidateDigits.isNotEmpty &&
      heardDigits.intersection(candidateDigits).isEmpty &&
      score > 0.5) {
    score = 0.5;
  }
  return score;
}

/// Minimum score for a fuzzy hit to be shown as a nearest match.
/// "chao sea"->Chelsea scores ~0.71; unrelated names stay below 0.55.
const fuzzySearchThreshold = 0.62;

/// Picks the search query to actually run from recognizer
/// [alternatives] (best first) against real [candidates] (team,
/// league or channel names currently loaded).
///
/// A known alias ("bay in" -> "bein") is preferred over a single
/// candidate so every beIN channel shows, not just one. Otherwise the
/// highest-scoring candidate across all alternatives wins when it
/// clears [fuzzySearchThreshold]; failing that, the alias-expanded
/// first alternative is returned so search still runs on something.
String? bestVoiceQuery(List<String> alternatives, Iterable<String> candidates) {
  final heard = alternatives
      .map(normalizeSearchText)
      .where((s) => s.isNotEmpty)
      .toList();
  if (heard.isEmpty) return null;
  for (final text in heard) {
    final expanded = expandVoiceAliases(text);
    // Identity aliases count too: heard "bein" must stay the broad
    // query, not collapse to the first beIN channel candidate.
    if (expanded != text || voiceAliases.containsKey(text)) {
      return expanded;
    }
  }
  String? bestCandidate;
  var bestScore = 0.0;
  final uniqueCandidates = <String>{};
  for (final candidate in candidates) {
    final name = candidate.trim();
    if (name.isEmpty || !uniqueCandidates.add(name.toLowerCase())) continue;
    for (final text in heard) {
      final score = fuzzySearchScore(text, name);
      if (score > bestScore) {
        bestScore = score;
        bestCandidate = name;
      }
    }
  }
  if (bestCandidate != null && bestScore >= fuzzySearchThreshold) {
    return bestCandidate;
  }
  return expandVoiceAliases(heard.first);
}
