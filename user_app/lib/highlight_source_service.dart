import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'network_endpoints.dart';

/// One highlights page. [serverFiltered] is false when the search RPC is
/// not deployed yet and results are the unfiltered page (the page then
/// filters locally and labels search as loaded-only, Viewer-32).
typedef HighlightsPage = ({
  List<Map<String, dynamic>> rows,
  bool serverFiltered,
});

class PublicHighlightsService {
  const PublicHighlightsService({this.client});

  final http.Client? client;
  static const pageSize = 25;

  // Highlights RPC is supported by Supabase and the relay only.
  // V1: independent Supabase first, Vercel gated fallback last, always.
  List<String> get _bases => [
        Uri.parse(independentPublicBase).origin,
        vercelBackupBase,
      ];

  // V26: overall deadline across routes (was up to ~48s of sequential
  // 12s attempts). Per-request timeout is capped by the time remaining.
  static const overallDeadline = Duration(seconds: 15);

  Future<List<Map<String, dynamic>>> _rpc(
    http.Client transport,
    String base,
    String function,
    Map<String, String> params, {
    required DateTime deadline,
  }) async {
    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      throw TimeoutException('Highlights deadline exceeded');
    }
    final uri = Uri.parse('$base/rest/v1/rpc/$function')
        .replace(queryParameters: params);
    final response = await transport
        .get(
          uri,
          headers: const {
            'Accept': 'application/json',
            'apikey': viewerPublicApiKey,
          },
        )
        .timeout(remaining < const Duration(seconds: 8)
            ? remaining
            : const Duration(seconds: 8));
    if (response.statusCode != 200) {
      throw _RpcStatus(response.statusCode);
    }
    final data = jsonDecode(response.body);
    if (data is! List) throw StateError('Highlights unavailable');
    return data
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  Future<List<Map<String, dynamic>>> list(int offset) =>
      _list(offset, DateTime.now().add(overallDeadline));

  Future<List<Map<String, dynamic>>> _list(
    int offset,
    DateTime deadline,
  ) async {
    final transport = client ?? http.Client();
    try {
      for (final base in _bases) {
        if (DateTime.now().isAfter(deadline)) break;
        try {
          return await _rpc(
            transport,
            base,
            'viewer_highlight_matches',
            {'p_offset': '$offset'},
            deadline: deadline,
          );
        } catch (_) {
          // Try the direct public route if the relay is unavailable.
        }
      }
      throw StateError('Highlights unavailable');
    } finally {
      if (client == null) transport.close();
    }
  }

  /// Viewer-32: server-side search/filter across all highlights. Falls
  /// back to the unfiltered page (local filtering) when the search RPC
  /// is not deployed yet (404), so this is safe before the migration.
  Future<HighlightsPage> search(
    int offset, {
    String query = '',
    String? league,
    bool todayOnly = false,
  }) async {
    final deadline = DateTime.now().add(overallDeadline);
    if (query.trim().isEmpty && league == null && !todayOnly) {
      return (rows: await _list(offset, deadline), serverFiltered: true);
    }
    final transport = client ?? http.Client();
    try {
      for (final base in _bases) {
        if (DateTime.now().isAfter(deadline)) break;
        try {
          final rows = await _rpc(
            transport,
            base,
            'viewer_highlight_matches_search',
            {
              'p_offset': '$offset',
              'p_query': query.trim(),
              if (league != null) 'p_league': league,
              'p_today_only': '$todayOnly',
            },
            deadline: deadline,
          );
          return (rows: rows, serverFiltered: true);
        } catch (error) {
          // 404/400 = migration not deployed yet; other failures try the
          // next route, then the unfiltered fallback below.
          debugPrint('[highlights] search route failed: $error');
        }
      }
    } finally {
      if (client == null) transport.close();
    }
    // Pre-migration / search-route failure: unfiltered page + local
    // filtering, inside the same overall deadline (V26). If this also
    // fails (offline), its error propagates.
    return (rows: await _list(offset, deadline), serverFiltered: false);
  }
}

class _RpcStatus implements Exception {
  const _RpcStatus(this.status);
  final int status;
}
