import 'admin_identity.dart';
import '../services/error_logging.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../analytics_service.dart';
import '../backend_endpoint.dart';
import '../network_endpoints.dart';
import '../source_route_policy.dart';
import 'gateway_request.dart';

/// Only reorder known configured gateway hosts; never accept a URL supplied
/// by a response or user input. Auth and role checks are unchanged.
List<String> prioritizeKnownGateway(List<String> known, String? preferred) {
  if (preferred == null || !known.contains(preferred)) {
    return List<String>.of(known);
  }
  return [preferred, ...known.where((base) => base != preferred)];
}

bool isSourceLinkResolution(String functionName, Object? body) =>
    const {'soco-links', 'source-match-list'}.contains(functionName) &&
    body is Map &&
    body['action'] == 'streams';

class FunctionGateway {
  static int _completedCount = 0;
  static String? _lastHealthyReadBase;
  static DateTime? _lastHealthyReadAt;
  static const _rememberFor = Duration(minutes: 5);
  static const _publicApiBase = String.fromEnvironment(
    'PUBLIC_API_BASE',
    defaultValue: cloudflarePublicBase,
  );
  // A3-1: Cloudflare first regardless of VPN signal; Vercel last.
  // Only a fresh verified-healthy persisted route may reorder.
  static List<String> get _gatewayBases => publicApiBases(
      primary: _publicApiBase, preferVercel: usesVercelBackend, followVpn: true);

  @visibleForTesting
  static void resetForTest() {
    _lastHealthyReadBase = null;
    _lastHealthyReadAt = null;
    _persistedLoad = null;
    _persistedForKey = null;
  }

  static Future<void>? _persistedLoad;
  static String? _persistedForKey;
  static String get _persistKey =>
      'nca_admin_gateway_route_${VpnRoute.active}';
  static Future<void> _loadPersistedRoute() {
    // A2-19: reload when the VPN state (persist key) changes; a route
    // remembered under VPN must not steer no-VPN traffic (or reverse).
    final key = _persistKey;
    if (_persistedLoad != null && _persistedForKey == key) {
      return _persistedLoad!;
    }
    _persistedForKey = key;
    _lastHealthyReadBase = null;
    _lastHealthyReadAt = null;
    return _persistedLoad = () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final saved = prefs.getString(key);
        if (_persistedForKey == key &&
            saved != null &&
            _gatewayBases.contains(saved)) {
          _lastHealthyReadBase = saved;
          _lastHealthyReadAt = DateTime.now();
        }
      } catch (error) {
        debugPrint('[gateway] persisted route load failed (${error.runtimeType})');
      }
    }();
  }
  static void _persistRoute(String base) {
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_persistKey, base);
      } catch (error) {
        debugPrint('[gateway] route persist failed (${error.runtimeType})');
      }
    }());
  }

  static Future<List<String>> _basesFor(
      String functionName, Object? body) async {
    final known = _gatewayBases;
    if (isSourceLinkResolution(functionName, body)) {
      final preferred = await sourceRoutePolicy.preferred();
      return prioritizeKnownGateway(known, preferred);
    }
    // A-05: remember the last healthy route (persisted per VPN state) so a
    // known-blocked Cloudflare is not re-timed-out on every request.
    await _loadPersistedRoute();
    final when = _lastHealthyReadAt;
    final fresh =
        when != null && DateTime.now().difference(when) < _rememberFor;
    return prioritizeKnownGateway(known, fresh ? _lastHealthyReadBase : null);
  }

  static Future<dynamic> invoke(String functionName,
      {Object? body, bool avoidVercel = false}) async {
    // A2-19: refuse oversized request bodies before spending a route.
    if (body != null && utf8.encode(jsonEncode(body)).length > 4 * 1024 * 1024) {
      throw StateError('Request is too large to send.');
    }
    final client = Supabase.instance.client;
    final token = await AdminIdentity.accessToken();
    final elapsed = Stopwatch()..start();
    if (token == null || token.isEmpty) {
      unawaited(AnalyticsService.capture('admin function failed', properties: {
        'function': functionName,
        'reason': 'no_admin_session',
      }));
      throw StateError('Admin session is not available.');
    }

    try {
      var routeBases = await _basesFor(functionName, body);
      if (avoidVercel) {
        // Secrets never ride the free-plan relay (A-27).
        routeBases =
            routeBases.where((base) => base != vercelBackupBase).toList();
      }
      final result = await GatewayRequest(
        bases: routeBases,
        totalTimeout: GatewayRequest.isGithubToggle(functionName, body)
            ? const Duration(seconds: 35)
            : functionName == 'channel-source-sync' &&
                body is Map &&
                const {'sync', 'github_preview', 'github_add', 'github_update_mapping'}.contains(body['action'])
            ? const Duration(seconds: 55)
            : functionName == 'channel-source-sync' &&
                body is Map &&
                const {'combat_catalog', 'combat_details'}.contains(body['action'])
            ? const Duration(seconds: 35)
            : null,
        routeTimeout: functionName == 'channel-source-sync' &&
                body is Map && body['action'] == 'github_preview'
            ? const Duration(seconds: 18)
            : functionName == 'channel-source-sync' &&
                body is Map &&
                const {'combat_catalog', 'combat_details'}.contains(body['action'])
            ? const Duration(seconds: 15)
            : null,
        send: (uri, bearer, timeout) async {
          final transport = http.Client();
          try {
            return await transport
                .post(uri,
                    headers: {
                      'Authorization': 'Bearer $bearer',
                      'Content-Type': 'application/json',
                      'Accept': 'application/json',
                      'Cache-Control': 'no-store',
                    },
                    body: jsonEncode(body ?? const <String, dynamic>{}))
                .timeout(timeout);
          } finally {
            transport.close();
          }
        },
        refresh: () async =>
            AdminIdentity.accessToken(refresh: true),
        direct: () async =>
            (await client.functions.invoke(functionName, body: body)).data,
      ).run(functionName, token, body: body);

      final bases = routeBases;
      if (result.base != null && GatewayRequest.canRetry(functionName, body)) {
        _lastHealthyReadBase = result.base;
        _lastHealthyReadAt = DateTime.now();
        _persistRoute(result.base!);
      }
      // A-13: Vercel success only proves Cloudflare failed if a Cloudflare
      // route was actually attempted before it.
      if (isSourceLinkResolution(functionName, body) &&
          result.base == vercelBackupBase &&
          bases.indexOf(vercelBackupBase) > 0) {
        sourceRoutePolicy.failed(cloudflarePublicBase);
      }
      if (result.base != null && GatewayRequest.canRetry(functionName, body)) {
        rememberVerifiedCloudflareBase(result.base!);
      }
      // A3-28: sample completed events (1/10), skip probe/resolution noise.
      _completedCount++;
      if (!isSourceLinkResolution(functionName, body) &&
          _completedCount % 10 == 0) unawaited(
          AnalyticsService.capture('admin function completed', properties: {
        'function': functionName,
        'duration_ms': elapsed.elapsedMilliseconds,
        'transport': result.base == null
            ? 'supabase_direct'
            : result.base == vercelBackupBase
                ? 'vercel_backup'
                : (Uri.parse(result.base!).host.endsWith('.workers.dev')
                    ? 'cloudflare_workers_dev'
                    : 'cloudflare_custom_domain'),
        if (result.statusCode != null) 'status_code': result.statusCode!,
      }));
      return result.data;
    } catch (error, stack) {
      logCaughtError('function gateway', error, stack);
      unawaited(AnalyticsService.capture('admin function failed', properties: {
        'function': functionName,
        'reason': 'request_failed',
        'duration_ms': elapsed.elapsedMilliseconds,
      }));
      rethrow;
    }
  }
}
