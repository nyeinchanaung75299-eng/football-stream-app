import 'dart:async';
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
    if (VpnRoute.active != null) {
      return Future.value(VpnRoute.preferRelay ? vercelBackupBase : cloudflarePublicBase);
    }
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

  Future<String> _probePrimary() async {
    final client = _clientFactory();
    var base = vercelBackupBase;
    try {
      final response = await client.get(
          Uri.parse('$cloudflarePublicBase/health'),
          headers: const {'Accept': 'application/json'}).timeout(probeTimeout);
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data is Map &&
            (data['ok'] == true ||
                data['status'] == 'ok' ||
                data['service'] is String)) base = cloudflarePublicBase;
      }
    } catch (error) {
      debugPrint('Cloudflare health probe failed (${error.runtimeType})');
    } finally {
      client.close();
    }
    _base = base;
    _until = _now().add(const Duration(minutes: 1));
    return base;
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
        if (VpnRoute.active == null) rethrow;
        return load(cloudflarePublicBase);
      }
      failed(base);
      return load(vercelBackupBase);
    }
  }
}

final sourceRoutePolicy = SourceRoutePolicy();
