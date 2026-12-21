import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'error_logging.dart';
import 'vpn_route.dart';
export 'vpn_route.dart';

const vercelBackupBase = 'https://nca25-live-relay.vercel.app';
const vercelBackupHost = 'nca25-live-relay.vercel.app'; // IMP-C7 single literal
const legacyVercelBase = 'https://nca-network-backup-test.vercel.app';
const legacyVercelHost = 'nca-network-backup-test.vercel.app';
const cloudflarePublicBase = 'https://football-api.nyeinchanaung.us.ci';
const independentPublicBase =
    'https://woggzixprvyjnfjzsglz.supabase.co/functions/v1/viewer-network-api';
const viewerPublicApiKey = 'sb_publishable_ka-rZxHdJUMYng6WJDDQUg_ZcWZJl3O';

/// Quality-35: every production endpoint literal belongs in this file.
/// Other files must reference these constants (ratchet-enforced by
/// scripts/check_quality_ratchets.py).
const cloudflarePublicBaseAlt = 'https://football-api.nyeinchanaung.ccwu.cc';
const supabaseDirectBase = 'https://woggzixprvyjnfjzsglz.supabase.co';
const githubPagesBase =
    'https://nyeinchanaung75299-eng.github.io/football-stream-app';
const posthogHost = 'https://us.i.posthog.com';
const vpnFreeViewerOrigin = 'https://nca.nyeinchanaung.us.ci';
const socoDirectBase = 'https://m.sutbongtv.com/match.html';
const channelEdgeBase = 'https://nca-channels.go.altare.global';
const supabaseRelayAltBase = 'https://supabase-api.nyeinchanaung.ccwu.cc';
const supabaseRelayBase = 'https://supabase-api.nyeinchanaung.us.ci';
const rawFeedBase =
    'https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public';

Map<String, String> publicApiHeaders(
  String base, {
  Map<String, String> extra = const {},
}) => {
  'Accept': 'application/json',
  if (base == independentPublicBase) 'apikey': viewerPublicApiKey,
  ...extra,
};

String independentImageUrl(String path, {String? version}) =>
    Uri.parse('$independentPublicBase$path')
        .replace(
          queryParameters: {
            'apikey': viewerPublicApiKey,
            if (version != null) 'v': version,
          },
        )
        .toString();

// Keep only currently supported public routes in the new Viewer build.
// The disabled workers.dev alias is not a useful automatic hedge.
String? _lastVerifiedPublicBase;
DateTime? _lastVerifiedAt;
const _publicRouteTtl = Duration(minutes: 30);
const _persistedRouteTtl = Duration(hours: 12);
// W-22: a persisted Vercel-first route expires after 30 minutes so a
// VPN/network change cannot keep web/APK spending the relay first.
const _persistedVercelRouteTtl = Duration(minutes: 30);
const _routeBaseKey = 'nca_public_route_base_v1';
const _routeAtKey = 'nca_public_route_at_v1';
const _routeVpnKey = 'nca_public_route_vpn_v1';

// V2: when the VPN signal changes mid-session, reachability assumptions
// from the old network are stale. Drop verified/cooldown memory so the
// next read re-probes in Cloudflare/independent-first order instead of
// staying stuck on Vercel (or on a now-blocked Cloudflare).
bool _vpnListenerInstalled = false;
void _installVpnListener() {
  if (_vpnListenerInstalled) return;
  _vpnListenerInstalled = true;
  VpnRoute.state.addListener(() {
    _lastVerifiedPublicBase = null;
    _lastVerifiedAt = null;
    _unavailableUntil.clear();
  });
}

// S1: longer negative cache so a blocked Cloudflare route is not re-probed
// (and does not delay the gated Vercel fallback) on every read.
const _publicRouteCooldown = Duration(minutes: 10);
final _unavailableUntil = <String, DateTime>{};

void rememberPublicApiFailure(String base, int status) {
  if (!_knownPublicApiBases().contains(base) ||
      (status != 403 && status != 429 && status < 500)) {
    return;
  }
  _unavailableUntil[base] = DateTime.now().add(_publicRouteCooldown);
  if (_lastVerifiedPublicBase == base) {
    _lastVerifiedPublicBase = null;
    _lastVerifiedAt = null;
  }
}


/// V8: session route-failure memory. Any transport failure (not only
/// 403/429/5xx) marks the route unavailable for the cooldown so playback
/// does not retry a known-blocked route on every line.
void rememberRouteFailure(String base) {
  if (!_knownPublicApiBases().contains(base)) return;
  _unavailableUntil[base] = DateTime.now().add(_publicRouteCooldown);
  if (_lastVerifiedPublicBase == base) {
    _lastVerifiedPublicBase = null;
    _lastVerifiedAt = null;
  }
}

bool routeKnownUnavailable(String base) {
  final until = _unavailableUntil[base];
  return until != null && until.isAfter(DateTime.now());
}

/// The recently verified route, if any. Playback follows the route that
/// actually delivered metadata (V1/V8) instead of guessing from VPN state.
String? get lastVerifiedPublicApiBase {
  final at = _lastVerifiedAt;
  if (at == null || DateTime.now().difference(at) > _publicRouteTtl) {
    return null;
  }
  return _lastVerifiedPublicBase;
}

void resetRouteMemoryForTest() {
  _lastVerifiedPublicBase = null;
  _lastVerifiedAt = null;
  _unavailableUntil.clear();
  _lastPersistedRouteAt = null;
  _lastPersistedRouteBase = null;
}

DateTime? _lastPersistedRouteAt;
String? _lastPersistedRouteBase;

void rememberVerifiedPublicApiBase(String base) {
  if (_knownPublicApiBases().contains(base)) {
    _unavailableUntil.remove(base);
    _lastVerifiedPublicBase = base;
    _lastVerifiedAt = DateTime.now();
    // V3-40: skip prefs churn when the same base was persisted recently.
    final persistedAt = _lastPersistedRouteAt;
    if (_lastPersistedRouteBase == base &&
        persistedAt != null &&
        DateTime.now().difference(persistedAt) <
            const Duration(minutes: 30)) {
      return;
    }
    _lastPersistedRouteBase = base;
    _lastPersistedRouteAt = DateTime.now();
    // S1: persist the last working route across restarts (allow-listed
    // bases only; never an arbitrary/upstream URL).
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_routeBaseKey, base);
        await prefs.setInt(
            _routeAtKey, _lastVerifiedAt!.millisecondsSinceEpoch);
        final vpn = VpnRoute.active;
        if (vpn == null) {
          await prefs.remove(_routeVpnKey);
        } else {
          await prefs.setBool(_routeVpnKey, vpn);
        }
      } catch (error, stack) {
        logCaughtError('endpoint probe', error, stack);
      }
    }());
  }
}

/// Restore the persisted last-working route (S1). Only allow-listed bases
/// within [_persistedRouteTtl] are honoured; ordering still keeps every
/// fallback, and Vercel remains last unless it was the verified route.
Future<void> restorePersistedPublicApiBase() async {
  if (_lastVerifiedPublicBase != null) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    final base = prefs.getString(_routeBaseKey);
    final at = prefs.getInt(_routeAtKey);
    if (base == null || at == null) return;
    final when = DateTime.fromMillisecondsSinceEpoch(at);
    final ttl = base == vercelBackupBase
        ? _persistedVercelRouteTtl
        : _persistedRouteTtl;
    if (!_knownPublicApiBases().contains(base) ||
        DateTime.now().difference(when) > ttl) {
      return;
    }
    // A route verified under a different VPN state must not lead now:
    // e.g. Vercel verified with VPN off yesterday must not stay first
    // after the user turns a VPN on (V1/V2). Unknown state is honoured.
    final savedVpn = prefs.getBool(_routeVpnKey);
    final currentVpn = VpnRoute.active;
    if (savedVpn != null && currentVpn != null && savedVpn != currentVpn) {
      return;
    }
    _lastVerifiedPublicBase = base;
    // W-22: keep the original verification time so ordering freshness
    // (_publicRouteTtl) is measured from verification, not app restart.
    _lastVerifiedAt = when;
  } catch (error, stack) {
    logCaughtError('endpoint probe', error, stack);
  }
}

List<String> _knownPublicApiBases({String? primary}) {
  final first = (primary ?? cloudflarePublicBase)
      .trim()
      .replaceAll(RegExp(r'/+$'), '');
  // V1: Cloudflare + independent Supabase first, Vercel last (gated
  // fallback) regardless of VPN state. Only a recently *verified* route
  // may lead (see publicApiBases), which is how a genuinely blocked ISP
  // still gets fast Vercel after the first verified failure.
  return <String>{
    if (first.isNotEmpty) first,
    independentPublicBase,
    cloudflarePublicBaseAlt,
    vercelBackupBase,
  }.toList();
}

/// Prefer the last verified public metadata route. Keep
/// fallback hosts; never accept an arbitrary or upstream-returned URL.
List<String> publicApiBases({String? primary}) {
  // V3-49: no preferVercel parameter; VPN state / caller preference must
  // not bypass the Vercel gate (V1). Verified reachability only.
  _installVpnListener();
  final known = _knownPublicApiBases(primary: primary);
  final now = DateTime.now();
  _unavailableUntil.removeWhere((_, expires) => !expires.isAfter(now));
  final available = known.where((base) => !_unavailableUntil.containsKey(base)).toList();
  final candidates = available.isEmpty ? known : available;
  final last = _lastVerifiedPublicBase;
  final at = _lastVerifiedAt;
  if (last == null ||
      at == null ||
      !candidates.contains(last) ||
      DateTime.now().difference(at) > _publicRouteTtl) {
    return candidates;
  }
  return [last, ...candidates.where((base) => base != last)];
}

/// Metadata hedges may try both Cloudflare aliases, but a slow successful
/// response must not also spend Vercel CPU. A verified operator-only route
/// can still lead immediately. This gate is local to a single read batch.
List<Future<T> Function()> publicApiRequests<T>(
  List<String> bases,
  Future<T> Function(String base) load, {
  void Function(String base)? onHealthy,
}) {
  var pending = bases.where((base) => base != vercelBackupBase).length;
  final gate = Completer<({bool ready, T? value})>();
  final gateBackup =
      bases.isNotEmpty && bases.first != vercelBackupBase && pending > 0;
  return bases
      .map(
        (base) => () async {
          if (gateBackup && base == vercelBackupBase) {
            final result = await gate.future;
            if (result.ready) return result.value as T;
          }
          try {
            final value = await load(base);
            onHealthy?.call(base);
            if (base != vercelBackupBase && !gate.isCompleted) {
              gate.complete((ready: true, value: value));
            }
            return value;
          } catch (error, stack) {
      logCaughtError('network_endpoints', error, stack);
            if (base != vercelBackupBase &&
                --pending == 0 &&
                !gate.isCompleted) {
              gate.complete((ready: false, value: null));
            }
            rethrow;
          }
        },
      )
      .toList();
}

String? recentCloudflareApiBase() {
  final base = _lastVerifiedPublicBase;
  final at = _lastVerifiedAt;
  return at != null &&
          DateTime.now().difference(at) < _publicRouteTtl &&
          const {
            cloudflarePublicBase,
            cloudflarePublicBaseAlt,
          }.contains(base)
      ? base
      : null;
}
