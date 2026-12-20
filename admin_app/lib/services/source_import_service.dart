import 'dart:convert';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

/// A retry of an uncertain write retains its UUID and exact payload. The DB
/// serializes imports on the match and commits the selected batch atomically.
class SourceImportService {
  SourceImportService(this.db);
  final SupabaseClient db;
  final _requests = <String, (String, DateTime)>{};
  static const _maxRequests = 50;
  static const _requestTtl = Duration(hours: 1);

  /// Order-insensitive identity (A-91).
  static Object? _canonical(Object? value) => switch (value) {
        Map m => {
            for (final k in m.keys.map((e) => e.toString()).toList()..sort())
              k: _canonical(m[k]),
          },
        List l => [for (final e in l) _canonical(e)],
        _ => value,
      };
  Future<Map<String, dynamic>> save(
      {required String matchId,
      required String source,
      required Map<String, dynamic> room,
      required List<Map<String, dynamic>> lines}) async {
    final identity =
        jsonEncode(_canonical([matchId, source, room, lines]));
    final now = DateTime.now();
    _requests.removeWhere((_, v) => now.difference(v.$2) > _requestTtl);
    while (_requests.length >= _maxRequests &&
        !_requests.containsKey(identity)) {
      _requests.remove(_requests.keys.first);
    }
    final requestId = _requests
        .putIfAbsent(identity, () => (const Uuid().v4(), now))
        .$1;
    final response = await db.rpc('import_match_source_lines', params: {
      'p_match_id': matchId,
      'p_source': source,
      'p_room': room,
      'p_lines': lines,
      'p_request_id': requestId,
    }).timeout(const Duration(seconds: 20));
    if (response is! Map || response['ok'] != true)
      throw StateError('Import was not confirmed.');
    _requests.remove(identity);
    return Map<String, dynamic>.from(response);
  }
}
