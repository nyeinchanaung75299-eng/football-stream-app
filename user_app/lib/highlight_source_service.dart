import 'dart:async';
import 'error_logging.dart';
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

  // V3-6: Cloudflare public API proxies /rest/v1, so highlights lead on
  // the verified Cloudflare alias, then independent Supabase, and only
  // then the gated Vercel relay (never an 8s direct-Supabase wait first).
  List<String> get _bases {
    final verified = lastVerifiedPublicApiBase;
    return <String>{
      // V-11: verified route leads regardless of transport (incl. Vercel
      // when it is the proven no-VPN route); unverified Vercel stays last.
      if (verified != null) verified,
      cloudflarePublicBase,
      cloudflarePublicBaseAlt,
      Uri.parse(independentPublicBase).origin,
      vercelBackupBase,
    }.toList();
  }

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
            : const Duration(seconds: 4));
    if (response.statusCode != 200) {
      throw _RpcStatus(response.statusCode, response.body);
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
        } catch (error, stack) {
      logCaughtError('highlight_source_service', error, stack);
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
    DateTime? deadlineOverride,
  }) async {
    final deadline = deadlineOverride ?? DateTime.now().add(overallDeadline);
    if (query.trim().isEmpty && league == null && !todayOnly) {
      return (rows: await _list(offset, deadline), serverFiltered: true);
    }
    final transport = client ?? http.Client();
    var notDeployed = false;
    Object? lastError;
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
          lastError = error;
          if (error is _RpcStatus && error.notDeployed) {
            notDeployed = true;
            break; // same RPC missing on every route; stop multiplying
          }
          debugPrint('[highlights] search route failed: $error');
        }
      }
    } finally {
      if (client == null) transport.close();
    }
    // V3-6: unfiltered fallback only when the search RPC is not deployed
    // (404/400). Transport/5xx failures surface instead of firing up to
    // four more RPCs against a struggling backend.
    if (!notDeployed) {
      throw lastError ?? StateError('Highlights unavailable');
    }
    return (rows: await _list(offset, deadline), serverFiltered: false);
  }

  /// V3-28: direct by-id fetch (additive RPC); falls back to paging the
  /// search results when the RPC is not deployed yet.
  Future<Map<String, dynamic>?> byId(String id, {String query = ''}) async {
    final deadline = DateTime.now().add(overallDeadline);
    final transport = client ?? http.Client();
    try {
      for (final base in _bases) {
        if (DateTime.now().isAfter(deadline)) break;
        try {
          final rows = await _rpc(transport, base, 'viewer_highlight_by_id',
              {'p_id': id}, deadline: deadline);
          if (rows.isNotEmpty) return rows.first;
          // V2-20: empty on one base may be stale; try the next base.
          continue;
        } catch (error) {
          if (error is _RpcStatus && error.notDeployed) {
            break; // not deployed; use paged search fallback below
          }
        }
      }
    } finally {
      if (client == null) transport.close();
    }
    // V-11: one deadline for the whole byId fallback, not per page.
    for (var page = 0; page < 4; page++) {
      if (DateTime.now().isAfter(deadline)) break;
      final rows = (await search(page * pageSize,
              query: query, deadlineOverride: deadline))
          .rows;
      for (final row in rows) {
        if (row['id']?.toString() == id) return row;
      }
      if (rows.length < pageSize) break;
    }
    return null;
  }
}

class _RpcStatus implements Exception {
  const _RpcStatus(this.status, [this.body = '']);
  final int status;
  final String body;
  // V-11: 400 is not-deployed only when the body says so (PGRST202 /
  // function-not-found); other 400s are real bad-request errors.
  bool get notDeployed =>
      status == 404 ||
      (status == 400 &&
          (body.contains('PGRST202') ||
              body.toLowerCase().contains('could not find the function') ||
              body.toLowerCase().contains('function') &&
                  body.toLowerCase().contains('does not exist')));
}
