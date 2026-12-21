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
const posthogHost = 'https://us.i.posthog.com';
/// A3-32: single shared build flag (default off; set via
/// --dart-define=ENABLE_NO_VPN_FALLBACK=1 only for no-VPN mirror builds).
const enableNoVpnFallback =
    String.fromEnvironment('ENABLE_NO_VPN_FALLBACK', defaultValue: '0') == '1';
const vpnFreeViewerOrigin = 'https://nca.nyeinchanaung.us.ci';
/// Placeholder line for a restored channel with no stream URL yet;
/// the channel stays hidden until a real line is added and published.
const restorePlaceholderStreamUrl = 'https://example.invalid/restore.m3u8';
const rawFeedBase =
    'https://raw.githubusercontent.com/nyeinchanaung75299-eng/football-stream-app/feed/public';

Map<String, String> publicApiHeaders(
  String base, {
  Map<String, String> extra = const {},
}) =>
    {
      'Accept': 'application/json',
      if (base == independentPublicBase) 'apikey': viewerPublicApiKey,
      ...extra,
    };

String independentImageUrl(String path, {String? version}) =>
    Uri.parse('$independentPublicBase$path').replace(
      queryParameters: {
        'apikey': viewerPublicApiKey,
        if (version != null) 'v': version,
      },
    ).toString();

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
