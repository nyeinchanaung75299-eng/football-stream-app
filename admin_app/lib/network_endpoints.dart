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
  if (followVpn && VpnRoute.active != null) preferVercel = VpnRoute.preferRelay;
  final first = (primary ?? cloudflarePublicBase)
      .trim()
      .replaceAll(RegExp(r'/+$'), '');
  return <String>{
    if (preferVercel) vercelBackupBase,
    if (first.isNotEmpty) first,
    cloudflarePublicBaseAlt,
    if (!preferVercel) vercelBackupBase,
  }.toList();
}

// The independent gateway exposes public catalog/guide/images only. Admin
// mutations must keep their existing authenticated FunctionGateway routes.
List<String> publicDataApiBases({bool preferVercel = false}) {
  // Auth reachability does not determine public guide/catalog reachability.
  // The independent metadata gateway works even when Auth needs Vercel.
  if (VpnRoute.active != null) return [...publicApiBases(), independentPublicBase];
  return <String>{independentPublicBase, ...publicApiBases()}.toList();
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
