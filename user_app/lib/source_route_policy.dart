import 'dart:async';
import 'error_logging.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'network_endpoints.dart';

/// Select a reachable route before expensive link extraction. Probe only a
/// small public health endpoint; never race duplicate provider/browser scans.
class SourceRoutePolicy {
  SourceRoutePolicy({
    http.Client Function()? clientFactory,
    String? Function()? knownPrimary,
    DateTime Function()? now,
    this.probeTimeout = const Duration(seconds: 2),
  }) : _clientFactory = clientFactory ?? http.Client.new,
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
    cloudflarePublicBaseAlt,
  };

  bool? _seenVpn;
  bool _vpnSeen = false;
  int _generation = 0; // V2-7: VPN/invalidate supersedes in-flight probe

  Future<String> preferred() {
    // V1/V2: VPN state never selects the route. A change only invalidates
    // the cached probe so reachability is re-verified on the new network.
    if (!_vpnSeen || _seenVpn != VpnRoute.active) {
      if (_vpnSeen) {
        _base = null;
        _until = null;
        _generation++;
        _probe = null;
      }
      _vpnSeen = true;
      _seenVpn = VpnRoute.active;
    }
    // A recent successful catalogue/read already proves network reachability.
    final known = _knownPrimary();
    // V3-2: a verified Cloudflare route clears a Vercel pin immediately.
    if (_cloudflare.contains(known)) {
      if (_base == vercelBackupBase) { _base = known; _until = null; }
      return Future.value(known!);
    }
    if (_base != null && _until != null && _now().isBefore(_until!)) {
      return Future.value(_base!);
    }
    final generation = _generation;
    return _probe ??= _probePrimary(generation).whenComplete(() {
      if (generation == _generation) _probe = null;
    });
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
      logCaughtError('source_route_policy', error, stack);
      return false;
    }
  }

  Future<String> _probePrimary(int generation) async {
    final client = _clientFactory();
    var base = vercelBackupBase;
    try {
      // V-10: first-success race — a fast alias must not wait for the
      // other alias's timeout. Loser result is ignored.
      final completer = Completer<String?>();
      var remaining = 2;
      for (final candidate in [cloudflarePublicBase, cloudflarePublicBaseAlt]) {
        unawaited(_probeBase(client, candidate).then((ok) {
          if (completer.isCompleted) return;
          if (ok) {
            completer.complete(candidate);
          } else if (--remaining == 0) {
            completer.complete(null);
          }
        }));
      }
      base = await completer.future ?? vercelBackupBase;
    } finally {
      client.close();
    }
    // V2-7: a probe started before a VPN change must not pin the route.
    if (generation == _generation) {
      _base = base;
      _until = _now().add(Duration(minutes: base == vercelBackupBase ? 5 : 15));
    }
    return base;
  }

  /// W-22: drop the cached route choice on network/VPN change so the
  /// next read re-probes Cloudflare instead of staying on Vercel.
  void invalidate() {
    _base = null;
    _until = null;
    _generation++;
    _probe = null;
  }

  final _cooldownUntil = <String, DateTime>{};
  bool _inCooldown(String base) {
    final until = _cooldownUntil[base];
    return until != null && _now().isBefore(until);
  }

  void failed(String base) {
    rememberRouteFailure(base);
    // V3-2: record failure for BOTH transports; a Vercel failure clears
    // the Vercel pin so the next tap re-probes Cloudflare first.
    _cooldownUntil[base] = _now().add(const Duration(minutes: 5));
    if (base == vercelBackupBase) {
      if (_base == vercelBackupBase) { _base = null; _until = null; }
      return;
    }
    if (!_cloudflare.contains(base)) return;
    final other = base == cloudflarePublicBase
        ? cloudflarePublicBaseAlt
        : cloudflarePublicBase;
    if (!_inCooldown(other)) {
      // V-10: other Cloudflare alias first, Vercel stays gated.
      if (_base == base || _base == vercelBackupBase) {
        _base = other;
        _until = _now().add(const Duration(minutes: 5));
      }
    } else if (!_inCooldown(vercelBackupBase)) {
      _base = vercelBackupBase;
      _until = _now().add(const Duration(minutes: 5));
    } else if (_base == base) { _base = null; _until = null; }
  }

  /// V3-2: only transport failures justify a second-transport retry.
  /// Format errors and authoritative 4xx (except 403/429) are returned
  /// as-is instead of duplicating an expensive extraction POST.
  static bool isTransportFailure(Object error) {
    // V2-8: only known transport types justify a fallback extraction;
    // type/programming errors surface instead of duplicating the POST.
    if (error is FormatException || error is TypeError) return false;
    if (error is TimeoutException) return true;
    if (error is http.ClientException) return true;
    final match = RegExp(r'HTTP (\d{3})').firstMatch(error.toString());
    if (match != null) {
      final status = int.parse(match.group(1)!);
      return status == 403 || status == 429 || status >= 500;
    }
    final text = error.toString().toLowerCase();
    return text.contains('socket') ||
        text.contains('connection') ||
        text.contains('network') ||
        text.contains('timed out') ||
        text.contains('timeout');
  }

  Future<T> read<T>(Future<T> Function(String base) load) async {
    final base = await preferred();
    try {
      final value = await load(base);
      // Record the route that actually delivered metadata; playback
      // follows it (V1/V8) instead of guessing from VPN state.
      rememberVerifiedPublicApiBase(base);
      return value;
    } catch (error) {
      if (!isTransportFailure(error)) rethrow;
      failed(base);
      // V-10: Cloudflare primary -> Cloudflare alt -> gated Vercel.
      // A timeout extraction is not re-run on Vercel (double cost);
      // the other Cloudflare alias still gets its chance.
      final known = _knownPrimary();
      final fallbacks = base == vercelBackupBase
          ? <String>{
              if (_cloudflare.contains(known)) known!,
              cloudflarePublicBase,
              cloudflarePublicBaseAlt,
            }.toList()
          : <String>[
              base == cloudflarePublicBase
                  ? cloudflarePublicBaseAlt
                  : cloudflarePublicBase,
              if (error is! TimeoutException) vercelBackupBase,
            ];
      Object? lastError = error;
      for (final fallback in fallbacks) {
        if (_inCooldown(fallback) && fallback != vercelBackupBase) continue;
        try {
          final value = await load(fallback);
          rememberVerifiedPublicApiBase(fallback);
          return value;
        } catch (error) {
          lastError = error;
          if (!isTransportFailure(error)) rethrow;
          failed(fallback);
          if (error is TimeoutException && fallback != vercelBackupBase) {
            break; // do not spend Vercel re-running a timed-out extraction
          }
        }
      }
      throw lastError ?? StateError('no route attempted');
    }
  }
}

final sourceRoutePolicy = SourceRoutePolicy();
