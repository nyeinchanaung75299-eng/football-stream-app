import 'package:shared_preferences/shared_preferences.dart';
import 'error_logging.dart';

/// Persist only channel IDs, never playback URLs, headers, or credentials.
class ChannelLibrary {
  ChannelLibrary();
  static final instance = ChannelLibrary();
  final Set<String> favorites = {};
  final List<String> recent = [];
  Future<void>? _loading;
  Future<void> _saving = Future.value();

  Future<void> load() => _loading ??= _load();
  // V35: bounded, deduped, null-safe ids.
  static const _maxFavorites = 200;
  static bool _validId(String id) => id.isNotEmpty && id != 'null';

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      favorites.addAll(
        (prefs.getStringList('nca_channel_favorites_v1') ?? [])
            .where(_validId)
            .take(_maxFavorites),
      );
      final seen = <String>{};
      recent.addAll(
        (prefs.getStringList('nca_channel_recent_v1') ?? [])
            .where((id) => _validId(id) && seen.add(id))
            .take(30),
      );
    } catch (error, stack) {
      logCaughtError('channel_library', error, stack);
      // V35: allow a later load() to retry instead of caching the failure
      // forever (duplicate-load-after-failure was the opposite bug: the
      // in-flight future is shared while loading, cleared only on error).
      _loading = null;
    }
  }

  Future<void> toggleFavorite(String id) async {
    if (!_validId(id)) return;
    await load();
    if (!favorites.remove(id) && favorites.length < _maxFavorites) {
      favorites.add(id);
    }
    await _save();
  }

  Future<void> recordRecent(String id) async {
    if (!_validId(id)) return;
    await load();
    recent.remove(id);
    recent.insert(0, id);
    if (recent.length > 30) recent.removeRange(30, recent.length);
    await _save();
  }

  Future<void> removeRecent(String id) async {
    await load();
    recent.remove(id);
    await _save();
  }

  Future<void> clearRecent() async {
    await load();
    recent.clear();
    await _save();
  }

  Future<void> _save() {
    final favoritesSnapshot = favorites.toList();
    final recentSnapshot = recent.toList();
    _saving = _saving.catchError((Object e, StackTrace s) { logCaughtError('channel library save', e, s); }).then((_) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('nca_channel_favorites_v1', favoritesSnapshot);
      await prefs.setStringList('nca_channel_recent_v1', recentSnapshot);
    });
    return _saving;
  }
}
