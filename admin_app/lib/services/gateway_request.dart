import 'dart:async';
import '../services/error_logging.dart';
import 'dart:convert';

import 'package:http/http.dart' as http;
import '../network_endpoints.dart';

class GatewayResult {
  const GatewayResult(this.data, {this.base, this.statusCode});
  final dynamic data;
  final String? base;
  final int? statusCode;
}

/// Sequential failover for repeatable requests, with one deadline for all
/// routes and session refresh. Uncertain writes are never automatically sent
/// to another route after a timeout/network error.
class GatewayRequest {
  GatewayRequest({
    required this.bases,
    required this.send,
    required this.refresh,
    required this.direct,
    this.onFallback,
    this.totalTimeout,
    this.routeTimeout,
  });

  final List<String> bases;
  final Future<http.Response> Function(Uri uri, String bearer, Duration timeout)
  send;
  final Future<String?> Function() refresh;
  final Future<dynamic> Function() direct;
  final void Function(String reason)? onFallback;
  final Duration? totalTimeout;
  final Duration? routeTimeout;

  // Setting an explicit boolean can be repeated after a dropped response.
  // Imports and other writes do not share that property.
  static bool isGithubToggle(String functionName, Object? body) =>
      functionName == 'channel-source-sync' &&
      body is Map &&
      body['action'] == 'github_toggle' &&
      body['enabled'] is bool;

  /// A-15: action allowlist. Only provably read-only actions may be
  /// replayed on another route. Stream scans, job start/pause/cancel,
  /// playback recording and source resolution (`streams`) are single-attempt
  /// so a timeout/502 cannot duplicate scans, jobs or upstream resolves.
  static bool canRetry(String functionName, Object? body) {
    if (isGithubToggle(functionName, body)) return true;
    final action = body is Map ? body['action'] : null;
    return switch (functionName) {
      'football-fixtures' => true,
      // start_job/pause_job/resume_job are idempotent server-side, so
      // route failover is safe (cancel_job is not: a replay 404s).
      'stream-health' => const {
          'job_status',
          'preview',
          'start_job',
          'pause_job',
          'resume_job',
        }.contains(action),
      'soco-links' || 'source-match-list' =>
        action == null || const {'catalog', 'details'}.contains(action),
      'channel-source-sync' => const {
          'catalog',
          'details',
          'combat_catalog',
          'combat_details',
          'github_sources',
          'github_preview',
          'github_mapping',
          'github_backup',
        }.contains(action),
      'system-monitor' => action == 'summary',
      // Audience preview is read-only; sends stay single-attempt.
      'viewer-notify' => action == 'preview_audience',
      _ => false,
    };
  }

  static String? _requestedSource(String functionName, Object? body) {
    if (!const {'source-match-list', 'soco-links'}.contains(functionName) ||
        body is! Map ||
        !body.containsKey('source')) {
      return null;
    }
    return (body['source'] ?? '').toString().trim().toLowerCase();
  }

  static bool _matchesRequestedSource(
    String functionName,
    Object? body,
    dynamic data,
  ) {
    if (isGithubToggle(functionName, body)) {
      if (data is! Map || data['ok'] is! bool) return false;
      // Older live versions already confirm successful changes with ok.
      return data['enabled'] == null ||
          data['enabled'] == (body as Map)['enabled'];
    }
    if (functionName == 'channel-source-sync' && body is Map) {
      final action = body['action'];
      if (action == 'combat_catalog' || action == 'combat_details') {
        if (data is! Map || data['ok'] != true) return false;
        return action == 'combat_catalog'
            ? data['entries'] is List
            : data['entry'] is Map;
      }
    }
    final expected = _requestedSource(functionName, body);
    if (expected == null) return true;
    if (data is! Map ||
        (data['source'] ?? '').toString().trim().toLowerCase() != expected) {
      return false;
    }
    if (functionName != 'source-match-list') return true;

    if (expected == 'highlights') {
      if (body is! Map || data['provider'] != body['provider'] || data['ok'] != true) return false;
      return switch (body['action'] ?? 'catalog') {
        'catalog' => data['entries'] is List,
        'details' => data['entry'] is Map,
        'check' => data['check'] is Map,
        _ => false,
      };
    }

    final matches = data['matches'];
    if (matches is! List) return false;
    return matches.every(
      (row) =>
          row is Map &&
          (row['source'] ?? '').toString().trim().toLowerCase() == expected,
    );
  }

  Future<GatewayResult> run(
    String functionName,
    String token, {
    Object? body,
  }) async {
    final repeatable = canRetry(functionName, body);
    final monitor = functionName == 'system-monitor';
    // T3-17: telegram-connect registers two bots; give it a real budget.
    final connect = functionName == 'telegram-connect';
    final limit = totalTimeout ??
        Duration(seconds: connect ? 60 : monitor ? 25 : 20);
    final perRoute = routeTimeout ??
        Duration(seconds: connect ? 55 : monitor ? 12 : 6);
    final elapsed = Stopwatch()..start();
    String accessToken = token;
    bool refreshed = false;
    bool phaseUsesRemainingBudget = false;
    var executedPossible = true;

    Duration remaining([Duration? maximum]) {
      final left = limit - elapsed.elapsed;
      if (left <= Duration.zero) {
        throw TimeoutException('Connection timed out. Please retry.');
      }
      if (maximum != null && maximum < left) {
        phaseUsesRemainingBudget = false;
        return maximum;
      }
      phaseUsesRemainingBudget = true;
      return left;
    }

    for (final base in bases) {
      final uri = Uri.parse(
        '$base/admin/functions/${Uri.encodeComponent(functionName)}',
      );
      http.Response response;
      try {
        var timeout = remaining(repeatable ? perRoute : null);
        response = await send(uri, accessToken, timeout).timeout(timeout);
        if (response.statusCode == 401 && !refreshed) {
          refreshed = true;
          final refreshTimeout = remaining(const Duration(seconds: 5));
          final nextToken = await refresh().timeout(refreshTimeout);
          if (nextToken != null && nextToken.isNotEmpty) {
            accessToken = nextToken;
            timeout = remaining(repeatable ? perRoute : null);
            response = await send(uri, accessToken, timeout).timeout(timeout);
          }
        }
      } catch (error) {
        if (!repeatable) {
          throw StateError(
            'Could not confirm the result. Refresh before trying again.',
          );
        }
        // The phase timeout already consumed the final request budget. A
        // timer can fire just before Stopwatch reports the exact deadline;
        // that tiny remainder must not permit another route or auth error.
        if (error is TimeoutException && phaseUsesRemainingBudget) rethrow;
        onFallback?.call('gateway_network_error');
        remaining();
        continue;
      }

      // A2-19: cap response size before decoding.
      if (response.bodyBytes.length > 32 * 1024 * 1024) {
        if (!repeatable) {
          throw StateError(
            'Could not confirm the result. Refresh before trying again.',
          );
        }
        onFallback?.call('gateway_response_too_large');
        remaining();
        continue;
      }
      dynamic decoded;
      if (response.body.trim().isNotEmpty) {
        try {
          decoded = jsonDecode(response.body);
        } catch (error, stack) {
          logCaughtError('gateway request', error, stack);
          decoded = response.body;
        }
      }
      if (response.statusCode >= 200 && response.statusCode < 300) {
        if (!_matchesRequestedSource(functionName, body, decoded)) {
          // A-16: a 2xx with the wrong shape may mean the write executed.
          // Only read-only requests may fail over; writes surface the
          // uncertain state instead of repeating on the next route/direct.
          if (!repeatable) {
            throw StateError(
              'Could not confirm the result. Refresh before trying again.',
            );
          }
          onFallback?.call('gateway_source_mismatch');
          remaining();
          continue;
        }
        return GatewayResult(
          decoded,
          base: base,
          statusCode: response.statusCode,
        );
      }
      final missing = response.statusCode == 404;
      final unavailable = const {402, 502, 503, 504}.contains(response.statusCode);
      // This platform response is emitted before Vercel invokes our function.
      // It is safe to fail over even a write that provably never executed.
      final deploymentDisabled = base == vercelBackupBase &&
          response.statusCode == 402 &&
          response.body.contains('DEPLOYMENT_DISABLED');
      // A-16: 404 failover only for reads, or when the response provably
      // came from a layer that never invoked the function.
      final notExecuted = deploymentDisabled ||
          response.body.contains('DEPLOYMENT_DISABLED') ||
          response.body.contains('FUNCTION_NOT_FOUND') ||
          response.body.contains('function not found');
      if (notExecuted) executedPossible = false;
      if ((missing && (repeatable || notExecuted)) ||
          deploymentDisabled ||
          (repeatable && unavailable)) {
        onFallback?.call('gateway_http_${response.statusCode}');
        remaining();
        continue;
      }
      if (!repeatable && (unavailable || missing)) {
        throw StateError(
          'Could not confirm the result. Refresh before trying again.',
        );
      }
      final detail = decoded is Map && decoded['error'] != null
          ? decoded['error'].toString()
          : 'HTTP ${response.statusCode}';
      throw Exception('Gateway error: $detail');
    }

    // A-16: never replay a write through the direct SDK fallback when a
    // gateway route may already have executed it.
    if (!repeatable && executedPossible) {
      throw StateError(
        'Could not confirm the result. Refresh before trying again.',
      );
    }
    // The SDK fallback shares the same deadline; it cannot leave the UI
    // waiting indefinitely after the gateway attempts have finished.
    dynamic directData;
    try {
      final timeout = remaining();
      directData = await direct().timeout(timeout);
    } catch (error, stack) {
      logCaughtError('gateway request', error, stack);
      if (!repeatable) {
        throw StateError(
          'Could not confirm the result. Refresh before trying again.',
        );
      }
      throw Exception('Could not connect. Check your connection and retry.');
    }
    if (!_matchesRequestedSource(functionName, body, directData)) {
      throw const FormatException(
        'The server returned data for a different stream source. Please retry.',
      );
    }
    return GatewayResult(directData);
  }
}
