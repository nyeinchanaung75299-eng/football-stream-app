/// Shared production endpoints (checklist #39): one copy for Viewer
/// and Admin instead of diverged per-app literals. App-specific
/// endpoints stay in each app's network_endpoints.dart, which
/// re-exports this file so existing imports keep working.
/// Quality-35: every production endpoint literal belongs here or in
/// an app network_endpoints.dart (ratchet-enforced).
const vercelBackupBase = 'https://nca25-live-relay.vercel.app';
const vercelBackupHost = 'nca25-live-relay.vercel.app';
const legacyVercelBase = 'https://nca-network-backup-test.vercel.app';
const legacyVercelHost = 'nca-network-backup-test.vercel.app';
const cloudflarePublicBase = 'https://football-api.nyeinchanaung.us.ci';
const cloudflarePublicBaseAlt = 'https://football-api.nyeinchanaung.ccwu.cc';
const independentPublicBase =
    'https://woggzixprvyjnfjzsglz.supabase.co/functions/v1/viewer-network-api';
const supabaseDirectBase = 'https://woggzixprvyjnfjzsglz.supabase.co';
const viewerPublicApiKey = 'sb_publishable_ka-rZxHdJUMYng6WJDDQUg_ZcWZJl3O';
const githubPagesBase =
    'https://nyeinchanaung75299-eng.github.io/football-stream-app';
const posthogHost = 'https://us.i.posthog.com';
const vpnFreeViewerOrigin = 'https://nca.nyeinchanaung.us.ci';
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

/// Cola/Fawa and friends: one display-name table for both apps
/// (previously re-typed in Viewer source browser, Admin health and
/// picker pages, free to drift).
const sourceDisplayNames = <String, String>{
  'live': 'Live',
  'live2': 'Live 2',
  'repository': 'Live 2',
  'soco': 'Soco',
  'yyzb': 'YYZB',
  'cola': 'ColaTV',
  'fawa': 'Fawa',
  'channels': 'Channels',
  'hl': 'HL',
  'highlights': 'Highlights',
  'combat': 'Combat Sports',
};

String sourceDisplayName(String source, {String fallback = 'Soco'}) =>
    sourceDisplayNames[source.toLowerCase()] ?? fallback;
