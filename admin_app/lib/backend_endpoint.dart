import 'dart:async';
import 'services/error_logging.dart';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'network_endpoints.dart';

// Admin authentication must use a verified Supabase Auth endpoint. A generic
// public /health response is not proof that a relay can serve GoTrue sign-in.
// The Admin SDK uses only direct Supabase and the Vercel Auth relay.
String? _selectedBackend;
String? get selectedBackend => _selectedBackend;
bool get usesVercelBackend => _selectedBackend == vercelBackupBase;

/// A3-1: VPN-off is only a hint, never proof direct/CF is unreachable
/// (shared vpn_route policy). Direct always gets a short 1.5s gate first;
/// Vercel (free plan) is probed only after that gate fails/times out.
/// A remembered Vercel route is likewise only used after the direct gate.
/// Only a real GoTrue health response can be selected.
Future<String> resolveSupabaseUrl({
  required String directUrl,
  required String publishableKey,
  String? preferredBase,
  bool? vpnActive,
}) async {
  final direct = directUrl.replaceAll(RegExp(r'/+$'), '');
  // vpnActive intentionally does not reorder routes (A3-1).
  final _ = vpnActive ?? VpnRoute.active;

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
    } catch (error, stack) {
      logCaughtError('backend endpoint', error, stack);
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

  // preferredBase is a hint only; direct gate runs first regardless.
  final _preferredHint = preferredBase;
  assert(_preferredHint == null || _preferredHint.isNotEmpty);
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
  // Direct still pending after the head start: first VERIFIED success
  // wins (A2-21). A fast failure (null) must not end the race before
  // the slower route's success arrives.
  final winner = Completer<String?>();
  var pending = 2;
  void settle(String? value) {
    if (value != null && !winner.isCompleted) {
      winner.complete(value);
    } else if (--pending == 0 && !winner.isCompleted) {
      winner.complete(null);
    }
  }

  unawaited(directFuture.then((ok) => settle(ok ? direct : null)));
  unawaited(vercelOk().then((ok) => settle(ok ? vercelBackupBase : null)));
  final chosen = await winner.future;
  return choose(chosen ?? direct);
}
