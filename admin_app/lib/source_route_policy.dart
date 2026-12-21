import 'dart:async';
import 'services/error_logging.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'network_endpoints.dart';

/// Select a reachable route before expensive link extraction. Probe only a
/// small public health endpoint; never race duplicate provider/browser scans.
class SourceRoutePolicy {
  SourceRoutePolicy(
      {http.Client Function()? clientFactory,
      String? Function()? knownPrimary,
      DateTime Function()? now,
      this.probeTimeout = const Duration(seconds: 4)})
      : _clientFactory = clientFactory ?? http.Client.new,
        _knownPrimary = knownPrimary ?? recentCloudflareApiBase,
        _now = now ?? DateTime.now;
  final http.Client Function() _clientFactory;
  final String? Function() _knownPrimary;
  final DateTime Function() _now;
  final Duration probeTimeout;
  String? _base;
  DateTime? _until;
  Future<String>? _probe;
  static const _cloudflare = {
    cloudflarePublicBase,
    cloudflarePublicBaseAlt
  };

  Future<String> preferred() {
    // A3-1: VPN-off still probes CF aliases; only verified failure
    // (cached with TTL below) selects Vercel.
    // A recent successful catalogue/read already proves network reachability.
    final known = _knownPrimary();
    if (_cloudflare.contains(known) &&
        (_base != vercelBackupBase ||
            _until == null ||
            !_now().isBefore(_until!))) return Future.value(known!);
    if (_base != null && _until != null && _now().isBefore(_until!))
      return Future.value(_base!);
    return _probe ??= _probePrimary().whenComplete(() => _probe = null);
  }

  // W-22: probe BOTH Cloudflare aliases in parallel before spending
  // Vercel; the ccwu.cc alias may be reachable when us.ci is blocked.
  Future<bool> _probeBase(http.Client client, String base) async {
    try {
      final response = await client
          .get(Uri.parse('$base/health'),
              headers: const {'Accept': 'application/json'})
          .timeout(probeTimeout);
      if (response.statusCode != 200) return false;
      final data = jsonDecode(response.body);
      return data is Map &&
          (data['ok'] == true ||
              data['status'] == 'ok' ||
              data['service'] is String);
    } catch (error, stack) {
      logCaughtError('source route policy', error, stack);
      return false;
    }
  }

  Future<String> _probePrimary() async {
    final client = _clientFactory();
    var base = vercelBackupBase;
    try {
      final results = await Future.wait([
        _probeBase(client, cloudflarePublicBase),
        _probeBase(client, cloudflarePublicBaseAlt),
      ]);
      if (results[0]) {
        base = cloudflarePublicBase;
      } else if (results[1]) {
        base = cloudflarePublicBaseAlt;
      }
    } finally {
      client.close();
    }
    _base = base;
    _until = _now().add(Duration(minutes: base == vercelBackupBase ? 1 : 1));
    return base;
  }

  /// W-22: drop the cached route choice on network/VPN change so the
  /// next read re-probes Cloudflare instead of staying on Vercel.
  void invalidate() {
    _base = null;
    _until = null;
  }

  void failed(String base) {
    if (!_cloudflare.contains(base)) return;
    _base = vercelBackupBase;
    _until = _now().add(const Duration(minutes: 1));
  }

  Future<T> read<T>(Future<T> Function(String base) load) async {
    final base = await preferred();
    try {
      return await load(base);
    } catch (error) {
      debugPrint('Source read failed (${error.runtimeType})');
      if (base == vercelBackupBase) {
        // Cached verified-CF-failure may be stale; one CF retry, then surface.
        try { return await load(cloudflarePublicBase); } catch (error, stack) { logCaughtError('source route policy', error, stack); rethrow; }
      }
      failed(base);
      return load(vercelBackupBase);
    }
  }
}

final sourceRoutePolicy = SourceRoutePolicy();
