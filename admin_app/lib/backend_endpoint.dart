import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'network_endpoints.dart';

// Admin authentication must use a verified Supabase Auth endpoint. A generic
// public /health response is not proof that a relay can serve GoTrue sign-in.
// The Admin SDK uses only direct Supabase and the Vercel Auth relay.
String? _selectedBackend;
String? get selectedBackend => _selectedBackend;
bool get usesVercelBackend => _selectedBackend == vercelBackupBase;

/// A-01: route by the VPN signal instead of racing direct Supabase against
/// the free-plan Vercel relay with a 150ms delay (which touched Vercel on
/// every cold start and could pin the whole session to it).
///  - VPN on: direct only; Vercel is probed only after direct fails.
///  - VPN off: Vercel first (direct is usually ISP-blocked); direct is the
///    fallback if the relay fails, so login still recovers.
///  - Unknown (web/iOS): direct gets a 1.5s head start before Vercel is
///    probed; a remembered route for this same network state goes first.
/// Only a real GoTrue health response can be selected.
Future<String> resolveSupabaseUrl({
  required String directUrl,
  required String publishableKey,
  String? preferredBase,
  bool? vpnActive,
}) async {
  final direct = directUrl.replaceAll(RegExp(r'/+$'), '');
  final vpn = vpnActive ?? VpnRoute.active;

  Future<bool> healthy(String base, String path, Duration timeout) async {
    final client = http.Client();
    try {
      final reply = await client.get(Uri.parse('$base$path'), headers: {
        'Accept': 'application/json',
        'apikey': publishableKey,
      }).timeout(timeout);
      if (reply.statusCode < 200 || reply.statusCode >= 300) return false;
      final body = jsonDecode(reply.body);
      return body is Map && body['name'] == 'GoTrue';
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  Future<bool> directOk() =>
      healthy(direct, '/auth/v1/health', const Duration(seconds: 3));
  Future<bool> vercelOk() =>
      healthy(vercelBackupBase, '/backend-health', const Duration(seconds: 4));

  String choose(String base) {
    _selectedBackend = base;
    return base;
  }

  if (vpn == true) {
    if (await directOk()) return choose(direct);
    if (await vercelOk()) return choose(vercelBackupBase);
    return choose(direct);
  }
  if (vpn == false) {
    if (await vercelOk()) return choose(vercelBackupBase);
    if (await directOk()) return choose(direct);
    return choose(direct);
  }
  // Unknown network: remembered route first (still health-checked), else
  // direct with a head start so a healthy direct route never touches Vercel.
  if (preferredBase == vercelBackupBase) {
    if (await vercelOk()) return choose(vercelBackupBase);
    if (await directOk()) return choose(direct);
    return choose(direct);
  }
  final directFuture = directOk();
  final raced = await Future.any<bool?>([
    directFuture.then<bool?>((ok) => ok),
    Future<bool?>.delayed(const Duration(milliseconds: 1500), () => null),
  ]);
  if (raced == true) return choose(direct);
  if (raced == false) {
    if (await vercelOk()) return choose(vercelBackupBase);
    return choose(direct);
  }
  // Direct still pending after the head start: race the relay against it.
  final winner = await Future.any<String?>([
    directFuture.then<String?>((ok) => ok ? direct : null),
    vercelOk().then<String?>((ok) => ok ? vercelBackupBase : null),
  ]);
  if (winner != null) return choose(winner);
  // One side failed fast; wait for the other before giving up.
  if (await directFuture) return choose(direct);
  return choose(direct);
}
