import 'admin_identity.dart';
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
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
  static String? _lastHealthyReadBase;
  static DateTime? _lastHealthyReadAt;
  static const _rememberFor = Duration(minutes: 5);
  static const _publicApiBase = String.fromEnvironment(
    'PUBLIC_API_BASE',
    defaultValue: cloudflarePublicBase,
  );
  // Prefer Cloudflare for Admin traffic; the operator backup remains available.
  static List<String> get _gatewayBases =>
      publicApiBases(primary: _publicApiBase, preferVercel: usesVercelBackend, followVpn: false);

  static Future<List<String>> _basesFor(
      String functionName, Object? body) async {
    final known = _gatewayBases;
    if (isSourceLinkResolution(functionName, body)) {
      final preferred = await sourceRoutePolicy.preferred();
      return prioritizeKnownGateway(known, preferred);
    }
    // Only read-only functions are replayed and route-optimized. An uncertain
    // write must continue on its original single-first route.
    if (!GatewayRequest.canRetry(functionName, body)) return known;
    if (VpnRoute.active != null) return publicApiBases(primary: _publicApiBase);
    final when = _lastHealthyReadAt;
    final fresh =
        when != null && DateTime.now().difference(when) < _rememberFor;
    return prioritizeKnownGateway(known, fresh ? _lastHealthyReadBase : null);
  }

  static Future<dynamic> invoke(String functionName, {Object? body}) async {
    final client = Supabase.instance.client;
    final token = await AdminIdentity.accessToken();
    final elapsed = Stopwatch()..start();
    unawaited(AnalyticsService.capture('admin function invoked',
        properties: {'function': functionName}));
    if (token == null || token.isEmpty) {
      unawaited(AnalyticsService.capture('admin function failed', properties: {
        'function': functionName,
        'reason': 'no_admin_session',
      }));
      throw StateError('Admin session is not available.');
    }

    try {
      final result = await GatewayRequest(
        bases: await _basesFor(functionName, body),
        totalTimeout: GatewayRequest.isGithubToggle(functionName, body)
            ? const Duration(seconds: 35)
            : functionName == 'channel-source-sync' &&
                body is Map &&
                const {'sync', 'github_preview', 'github_add', 'github_update_mapping'}.contains(body['action'])
            ? const Duration(seconds: 55)
            : null,
        routeTimeout: functionName == 'channel-source-sync' &&
                body is Map && body['action'] == 'github_preview'
            ? const Duration(seconds: 18)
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
        onFallback: (reason) => unawaited(AnalyticsService.capture(
            'admin function fallback used',
            properties: {'function': functionName, 'reason': reason})),
      ).run(functionName, token, body: body);

      if (result.base != null &&
          GatewayRequest.canRetry(functionName, body) &&
          !isSourceLinkResolution(functionName, body)) {
        _lastHealthyReadBase = result.base;
        _lastHealthyReadAt = DateTime.now();
      }
      if (isSourceLinkResolution(functionName, body) &&
          result.base == vercelBackupBase) {
        sourceRoutePolicy.failed(cloudflarePublicBase);
      }
      if (result.base != null && GatewayRequest.canRetry(functionName, body)) {
        rememberVerifiedCloudflareBase(result.base!);
      }
      unawaited(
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
    } catch (_) {
      unawaited(AnalyticsService.capture('admin function failed', properties: {
        'function': functionName,
        'reason': 'request_failed',
        'duration_ms': elapsed.elapsedMilliseconds,
      }));
      rethrow;
    }
  }
}
