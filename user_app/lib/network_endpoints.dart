import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import 'vpn_route.dart';
export 'vpn_route.dart';

const vercelBackupBase = 'https://nca25-live-relay.vercel.app';
const legacyVercelBase = 'https://nca-network-backup-test.vercel.app';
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
const _routeBaseKey = 'nca_public_route_base_v1';
const _routeAtKey = 'nca_public_route_at_v1';

// S1: longer negative cache so a blocked Cloudflare route is not re-probed
// (and does not delay the gated Vercel fallback) on every read.
const _publicRouteCooldown = Duration(minutes: 10);
final _unavailableUntil = <String, DateTime>{};

void rememberPublicApiFailure(String base, int status) {
  if (!_knownPublicApiBases().contains(base) ||
      (status != 403 && status != 429 && status < 500)) return;
  _unavailableUntil[base] = DateTime.now().add(_publicRouteCooldown);
  if (_lastVerifiedPublicBase == base) {
    _lastVerifiedPublicBase = null;
    _lastVerifiedAt = null;
  }
}


void rememberVerifiedPublicApiBase(String base) {
  if (_knownPublicApiBases().contains(base)) {
    _unavailableUntil.remove(base);
    _lastVerifiedPublicBase = base;
    _lastVerifiedAt = DateTime.now();
    // S1: persist the last working route across restarts (allow-listed
    // bases only; never an arbitrary/upstream URL).
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_routeBaseKey, base);
        await prefs.setInt(
            _routeAtKey, _lastVerifiedAt!.millisecondsSinceEpoch);
      } catch (_) {}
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
    if (!_knownPublicApiBases().contains(base) ||
        DateTime.now().difference(when) > _persistedRouteTtl) return;
    _lastVerifiedPublicBase = base;
    // Treat a restored route as recently verified for ordering; a failed
    // read still records a failure and reorders immediately.
    _lastVerifiedAt = DateTime.now();
  } catch (_) {}
}

List<String> _knownPublicApiBases({
  String? primary,
  bool preferVercel = false,
}) {
  final first = (primary ?? cloudflarePublicBase)
      .trim()
      .replaceAll(RegExp(r'/+$'), '');
  return <String>{
    if (preferVercel) vercelBackupBase,
    if (first.isNotEmpty) first,
    independentPublicBase,
    cloudflarePublicBaseAlt,
    if (!preferVercel) vercelBackupBase,
  }.toList();
}

/// Prefer the last verified public metadata route. Keep
/// fallback hosts; never accept an arbitrary or upstream-returned URL.
List<String> publicApiBases({String? primary, bool preferVercel = false}) {
  final known = _knownPublicApiBases(
    primary: primary,
    preferVercel: VpnRoute.active == null ? preferVercel : VpnRoute.preferRelay,
  );
  final now = DateTime.now();
  _unavailableUntil.removeWhere((_, expires) => !expires.isAfter(now));
  final available = known.where((base) => !_unavailableUntil.containsKey(base)).toList();
  final candidates = available.isEmpty ? known : available;
  if (VpnRoute.active != null) return candidates;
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
          } catch (_) {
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
