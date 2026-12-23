import 'vpn_route.dart';
export 'vpn_route.dart';
import 'package:nca_shared/network_endpoints.dart';
export 'package:nca_shared/network_endpoints.dart';


/// Shared literals live in nca_shared (checklist #39); only
/// app-specific endpoints remain below.
/// Placeholder line for a restored channel with no stream URL yet;
/// the channel stays hidden until a real line is added and published.
const restorePlaceholderStreamUrl = 'https://example.invalid/restore.m3u8';


// Prefer the supported Cloudflare routes. Retain the operator-reachable
// Vercel route as a last fallback for networks that cannot reach Cloudflare.
List<String> publicApiBases({String? primary, bool preferVercel = false, bool followVpn = true}) {
  // A3-1: VPN-off / Auth-on-Vercel must not reorder to Vercel-first.
  // Cloudflare primary+alt first; Vercel gated last fallback only.
  final first = (primary ?? cloudflarePublicBase)
      .trim()
      .replaceAll(RegExp(r'/+$'), '');
  return <String>{
    if (first.isNotEmpty && first != vercelBackupBase) first,
    cloudflarePublicBase,
    cloudflarePublicBaseAlt,
    vercelBackupBase,
  }.toList();
}

// The independent gateway exposes public catalog/guide/images only. Admin
// mutations must keep their existing authenticated FunctionGateway routes.
List<String> publicDataApiBases({bool preferVercel = false}) {
  // A-03: [preferVercel] (the Auth route) must not reorder public data.
  // VPN on: Cloudflare first. VPN off/unknown: the independent Supabase
  // gateway first (it works without VPN). Vercel is always last.
  final cf = <String>[cloudflarePublicBase, cloudflarePublicBaseAlt];
  if (VpnRoute.active == true) {
    return <String>{...cf, independentPublicBase, vercelBackupBase}.toList();
  }
  return <String>{independentPublicBase, ...cf, vercelBackupBase}.toList();
}

String? _verifiedCloudflareBase;
DateTime? _verifiedCloudflareAt;
void rememberVerifiedCloudflareBase(String base) {
  if (!const {
    cloudflarePublicBase,
    cloudflarePublicBaseAlt
  }.contains(base)) return;
  _verifiedCloudflareBase = base;
  _verifiedCloudflareAt = DateTime.now();
}

String? recentCloudflareApiBase() => _verifiedCloudflareAt != null &&
        DateTime.now().difference(_verifiedCloudflareAt!) <
            const Duration(minutes: 2)
    ? _verifiedCloudflareBase
    : null;
