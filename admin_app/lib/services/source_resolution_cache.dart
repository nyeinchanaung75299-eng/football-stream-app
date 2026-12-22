import 'dart:async';
import 'dart:convert';

/// Session-memory only, bounded, never writes URLs/credentials to disk.
class SourceResolutionCache {
  static final _values =
      <String, ({Map<String, dynamic> value, DateTime at})>{};
  static final _inFlight = <String, Future<Map<String, dynamic>>>{};
  static final _sequences = <String, int>{};
  static String? _owner;
  static int _epoch = 0;
  static void bind(String? owner) {
    if (_owner != owner) {
      clear();
      _owner = owner;
    }
  }

  static void clear() {
    _epoch++;
    _values.clear();
    _inFlight.clear();
    _sequences.clear();
    _owner = null;
  }

  static Future<Map<String, dynamic>> load(String source,
      Map<String, dynamic> room, Future<Map<String, dynamic>> Function() fetch,
      {bool force = false}) {
    // Canonical key: map order must not fragment the cache (A-14).
    Object? canon(Object? v) => v is Map
        ? {for (final k in v.keys.map((k) => '$k').toList()..sort()) k: canon(v[k])}
        : v is List
            ? [for (final e in v) canon(e)]
            : v;
    final key = jsonEncode([source, canon(room)]);
    final old = _values[key];
    bool unexpired(Map<String, dynamic> data) {
      final lines = data['lines'];
      if (lines is! List || lines.isEmpty) return false;
      return lines.every((line) {
        final expiry = line is Map
            ? DateTime.tryParse('${line['expires_at'] ?? ''}')
            : null;
        return expiry == null ||
            expiry.isAfter(DateTime.now().add(const Duration(seconds: 15)));
      });
    }

    Map<String, dynamic> copy(Map<String, dynamic> v) =>
        Map<String, dynamic>.from(jsonDecode(jsonEncode(v)) as Map);
    if (!force &&
        old != null &&
        unexpired(old.value) &&
        DateTime.now().difference(old.at) < const Duration(seconds: 30))
      return Future.value(copy(old.value));
    // A-14: force means a new request, not the stale in-flight one.
    final pending = _inFlight[key];
    if (!force && pending != null) return pending.then(copy);
    final epoch = _epoch;
    // A2-20: only the newest load for a key may populate the cache;
    // a slower stale force-refresh cannot overwrite fresher data.
    final sequence = (_sequences[key] ?? 0) + 1;
    _sequences[key] = sequence;
    final result = Future<Map<String, dynamic>>.sync(fetch);
    _inFlight[key] = result;
    unawaited(result.then((value) {
      if (epoch == _epoch && _sequences[key] == sequence && unexpired(value)) {
        if (_values.length >= 100) _values.remove(_values.keys.first);
        _values[key] = (value: value, at: DateTime.now());
      }
    }, onError: (Object _, StackTrace __) {}).whenComplete(() {
      if (identical(_inFlight[key], result)) _inFlight.remove(key);
    }));
    return result.then(copy);
  }
}
