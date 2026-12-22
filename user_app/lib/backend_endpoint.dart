import 'dart:async';
import 'error_logging.dart';
import 'dart:convert';
import 'package:flutter/foundation.dart' show debugPrint;

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'network_endpoints.dart';

const vpnFreeSupabaseRelays = <String>[
  cloudflarePublicBase,
  supabaseRelayAltBase,
  supabaseRelayBase,
  vercelBackupBase,
];

String? _selectedBackend;
DateTime? _selectedAt;
String? _selectedForDirect;
bool? _selectedVpn;
String? get selectedBackend => _selectedBackend;
bool get usesVercelBackend => _selectedBackend == vercelBackupBase;

// V3: a verified selection is reused for 30 minutes on the same network
// instead of re-racing (and re-invoking Vercel) on every cold start.
const _selectionTtl = Duration(minutes: 30);

void _rememberSelection(String base, String direct) {
  _selectedBackend = base;
  _selectedAt = DateTime.now();
  _selectedForDirect = direct;
  _selectedVpn = VpnRoute.active;
  // V3-9: persist the verified backend so cold starts skip the race
  // (and the gated Vercel probe) while it is still fresh.
  unawaited(() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('nca_backend_base_v1', base);
      await prefs.setInt(
          'nca_backend_at_v1', _selectedAt!.millisecondsSinceEpoch);
      await prefs.setString('nca_backend_direct_v1', direct);
      final vpn = VpnRoute.active;
      if (vpn == null) {
        await prefs.remove('nca_backend_vpn_v1');
      } else {
        await prefs.setBool('nca_backend_vpn_v1', vpn);
      }
    } catch (error) {
      debugPrint('[backend] persist failed: $error');
    }
  }());
}

Future<String?> _restorePersistedSelection(String direct) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final base = prefs.getString('nca_backend_base_v1');
    final at = prefs.getInt('nca_backend_at_v1');
    if (base == null || at == null) return null;
    if (prefs.getString('nca_backend_direct_v1') != direct) return null;
    if (!vpnFreeSupabaseRelays.contains(base) && base != direct) return null;
    final when = DateTime.fromMillisecondsSinceEpoch(at);
    final ttl = base == vercelBackupBase
        ? const Duration(minutes: 30)
        : const Duration(hours: 12);
    final age = DateTime.now().difference(when);
    if (age.isNegative || age > ttl) {
      await prefs.remove('nca_backend_base_v1');
      await prefs.remove('nca_backend_at_v1');
      return null;
    }
    final savedVpn = prefs.getBool('nca_backend_vpn_v1');
    final currentVpn = VpnRoute.active;
    if (savedVpn != null && currentVpn != null && savedVpn != currentVpn) {
      return null;
    }
    _selectedBackend = base;
    _selectedAt = when;
    _selectedForDirect = direct;
    _selectedVpn = currentVpn;
    return base;
  } catch (error, stack) {
      logCaughtError('backend_endpoint', error, stack);
    return null;
  }
}

void resetBackendSelectionForTest() {
  _selectedBackend = null;
  _selectedAt = null;
  _selectedForDirect = null;
  _selectedVpn = null;
}

Future<String> resolveSupabaseUrl({
  required String directUrl,
  required String publishableKey,
}) async {
  final normalizedDirect = directUrl.replaceAll(RegExp(r'/+$'), '');
  final cached = _selectedBackend;
  final cachedAt = _selectedAt;
  if (cached != null &&
      cachedAt != null &&
      _selectedForDirect == normalizedDirect &&
      _selectedVpn == VpnRoute.active &&
      !DateTime.now().difference(cachedAt).isNegative &&
      DateTime.now().difference(cachedAt) < _selectionTtl) {
    return cached;
  }
  final persisted = await _restorePersistedSelection(normalizedDirect);
  if (persisted != null) return persisted;
  final candidates = <({String base, Uri health, bool direct})>[
    for (final relay in vpnFreeSupabaseRelays)
      (
        base: relay,
        health: Uri.parse(
          relay == vercelBackupBase
              ? '$relay/backend-health'
              : relay == cloudflarePublicBase
              ? '$relay/auth/v1/health'
              : '$relay/health',
        ),
        direct: false,
      ),
    (
      base: normalizedDirect,
      health: Uri.parse('$normalizedDirect/auth/v1/health'),
      direct: true,
    ),
  ];

  final completer = Completer<String>();
  var remaining = candidates.length;

  final clients = <http.Client>[];
  for (final candidate in candidates) {
    final client = http.Client();
    clients.add(client);
    () async {
      try {
        if (candidate.base == vercelBackupBase) {
          // V3: Vercel is a gated fallback, not a 150ms hedge. Only a
          // slow/failed non-Vercel field may invoke it.
          await Future<void>.delayed(const Duration(milliseconds: 1800));
          if (completer.isCompleted) return;
        }
        final response = await client
            .get(
              candidate.health,
              headers: {
                'Accept': 'application/json',
                if (candidate.direct || candidate.base == cloudflarePublicBase ||
                    candidate.base == vercelBackupBase)
                  'apikey': publishableKey,
              },
            )
            .timeout(
              Duration(seconds: candidate.base == vercelBackupBase ? 5 : 3),
            );

        final decoded = jsonDecode(response.body);
        final healthy =
            (candidate.direct &&
                decoded is Map &&
                decoded['name'] == 'GoTrue') ||
            ((candidate.base == cloudflarePublicBase || candidate.base == vercelBackupBase) &&
                decoded is Map &&
                decoded['name'] == 'GoTrue') ||
            (candidate.base != cloudflarePublicBase && candidate.base != vercelBackupBase &&
                decoded is Map &&
                decoded['ok'] == true &&
                decoded['service'] == 'supabase-relay');
        if (!completer.isCompleted &&
            healthy &&
            response.statusCode >= 200 &&
            response.statusCode < 300) {
          _rememberSelection(candidate.base, normalizedDirect);
          completer.complete(candidate.base);
        }
      } catch (error, stack) {
      logCaughtError('backend_endpoint', error, stack);
        // Another relay/direct candidate may still work.
      } finally {
        client.close();
        remaining -= 1;
        if (remaining == 0 && !completer.isCompleted) {
          // Do not cache an unverified fallback selection.
          _selectedBackend = normalizedDirect;
          _selectedAt = null;
          completer.complete(normalizedDirect);
        }
      }
    }();
  }

  try {
    return await completer.future;
  } finally {
    for (final client in clients) {
      client.close();
    }
  }
}
