import 'network_endpoints.dart';

const _protectedPlaybackHosts = <String>{
  'football-api.nyeinchanaung.us.ci',
  'football-api.nyeinchanaung.ccwu.cc',
  'football-public-api.nyeinchanaung75299-eng.workers.dev',
  'nca-network-backup-test.vercel.app',
  vercelBackupHost,
};
const _relayTransports = {'vercel-fallback', 'cloudflare-fallback'};

/// Backend-3: the Worker no longer sends inline `key_data` in stream
/// lists. A ClearKey line instead carries `has_clearkey` plus a
/// `clearkey_license_url` inside the same encrypted `/p/<token>/`
/// session (`.../p/<token>/clearkey`). Players fetch the JWK license
/// from that URL at play time. Legacy inline `keyId`/`keyData` pairs
/// (old backend, or `LEGACY_CLEARKEY_INLINE=1`) keep working.
///
/// Only a license URL on a fixed protected host with a
/// `/p/<token>/clearkey` path is trusted; anything else is dropped so
/// a source response cannot point the player at an arbitrary license
/// server. When the server flags `has_clearkey` but omits the URL, it
/// is derived from the protected stream token.
Uri? _trustedLicenseUri(Object? raw) {
  final uri = Uri.tryParse((raw ?? '').toString().trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.userInfo.isNotEmpty ||
      !_protectedPlaybackHosts.contains(uri.host)) {
    return null;
  }
  final segments = uri.pathSegments;
  if (segments.length != 3 ||
      segments[0] != 'p' ||
      segments[1].isEmpty ||
      segments[2] != 'clearkey') {
    return null;
  }
  return Uri(
    scheme: 'https',
    host: uri.host,
    pathSegments: segments,
  );
}

Uri? _derivedLicenseUri(Uri? streamUri) {
  if (streamUri == null) return null;
  final segments = streamUri.pathSegments;
  if (segments.length < 2 || segments[0] != 'p' || segments[1].isEmpty) {
    return null;
  }
  return Uri(
    scheme: 'https',
    host: streamUri.host,
    pathSegments: ['p', segments[1], 'clearkey'],
  );
}

/// One selectable row per actual stream. A verified relay response can be used
/// first while retaining the other transport for recovery.
/// Rewriting a protected route preserves its encrypted token, headers and DRM.
/// The ClearKey license URL is rewritten to the same route host as the
/// stream URL (and paired with the fallback route), so a route switch
/// never sends the license request to the route that just failed and
/// never adds traffic to the other transport.
String _licenseIdentity(Map<String, dynamic> row) {
  final raw = '${row['clearkeyLicenseUrl'] ?? row['clearkey_license_url'] ?? ''}';
  final uri = Uri.tryParse(raw);
  // Same token on another route host is the same license.
  return uri != null && uri.path.startsWith('/p/') ? uri.path : raw;
}

List<Map<String, dynamic>> playbackSources(
  List<Map<String, dynamic>> sources, {
  bool? useVercel,
  bool fallbackForDrmOnly = false,
  bool preferResponseRoute = false,
  String? viewerTab,
}) {
  final output = <Map<String, dynamic>>[];
  final seen = <String>{};
  final originals = sources.where(isVisiblePlaybackLine).toList();
  for (final source in originals.isEmpty ? sources : originals) {
    final row = Map<String, dynamic>.from(source);
    final raw = _sourceUrl(row);
    final uri = Uri.tryParse(raw);
    final protected =
        uri != null &&
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        _protectedPlaybackHosts.contains(uri.host) &&
        uri.path.startsWith('/p/');
    // V1/V8: playback follows verified reachability, never VPN state.
    // Vercel leads only when explicitly requested, when the response
    // itself came via Vercel, when Vercel is the recently verified
    // metadata route, or when Cloudflare is known-unavailable. Otherwise
    // Cloudflare leads and Vercel is the gated recovery route (which is
    // what keeps no-VPN DASH ClearKey working via POST /p/<token>/clearkey
    // after a verified Cloudflare failure).
    // V3-1: preserve the verified Cloudflare alias (ccwu.cc) instead of
    // rewriting playback to the possibly-blocked primary (us.ci). Order:
    // verified/response Cloudflare alias -> primary -> gated Vercel.
    final verified = lastVerifiedPublicApiBase;
    final responseBase = uri == null
        ? null
        : uri.host == Uri.parse(cloudflarePublicBaseAlt).host
        ? cloudflarePublicBaseAlt
        : uri.host == Uri.parse(cloudflarePublicBase).host
        ? cloudflarePublicBase
        : null;
    final cloudflareLead =
        (verified == cloudflarePublicBaseAlt ||
            verified == cloudflarePublicBase)
        ? verified!
        : (preferResponseRoute && responseBase != null)
        ? responseBase
        : cloudflarePublicBase;
    final relay = useVercel ??
        ((preferResponseRoute &&
                uri?.host == Uri.parse(vercelBackupBase).host) ||
            verified == vercelBackupBase ||
            (routeKnownUnavailable(cloudflarePublicBase) &&
                routeKnownUnavailable(cloudflarePublicBaseAlt) &&
                !routeKnownUnavailable(vercelBackupBase)));
    final leadBase = relay ? vercelBackupBase : cloudflareLead;
    final url = protected
        ? uri.replace(host: Uri.parse(leadBase).host).toString()
        : raw;
    // V3-30: identity includes headers/key/resolution so lines that only
    // differ by Referer/Origin/ClearKey are not collapsed into one.
    final headers = row['headers'];
    String headerValue(String name) => headers is Map
        ? (headers[name] ?? headers[name.toLowerCase()] ?? '').toString()
        : '';
    final identity =
        '${protected ? uri.replace(host: Uri.parse(cloudflarePublicBase).host).toString() : url}'
        '|${headerValue('Referer')}${row['referer'] ?? ''}|${headerValue('Origin')}${row['origin'] ?? ''}'
        '|${headerValue('User-Agent')}${row['userAgent'] ?? row['user_agent'] ?? ''}'
        '|${row['keyId'] ?? row['key_id'] ?? ''}'
        '|${row['resolution'] ?? row['quality'] ?? ''}'
        // V-27: UA/type/license/blocked/label differences must not collapse.
        '|${row['streamType'] ?? row['stream_type'] ?? ''}'
        '|${_licenseIdentity(row)}'
        '|${row['hasClearKey'] ?? row['has_clearkey'] ?? ''}'
        '|${row['blockedReason'] ?? row['blocked_reason'] ?? ''}'
        // Protected aliases of one token are one line whatever the
        // label; direct lines keep label in identity.
        '|${protected ? '' : row['label'] ?? ''}';
    if (!seen.add(identity)) continue;
    if (row.containsKey('url')) row['url'] = url;
    if (row.containsKey('stream_url')) row['stream_url'] = url;
    if (_relayTransports.contains(row['transport'])) {
      row['id'] = (row['id'] ?? '').toString().replaceFirst(
        RegExp(r'-(vpn-free|cloudflare-alt)$'),
        '',
      );
      row['label'] = (row['label'] ?? 'Server').toString().replaceFirst(
        RegExp(r' • (VPN-free backup|Network backup)$'),
        '',
      );
    }
    row.remove('transport');
    if (viewerTab != null) row['viewerTab'] = viewerTab;
    // Never trust route metadata from a source response. Derive the fallback
    // solely from our fixed protected hosts, retaining the opaque token.
    row.remove('routeFallbackUrl');
    row.remove('routeFallbackLicenseUrl');
    row.remove('routeFallback2Url');
    row.remove('routeFallback2LicenseUrl');

    // Backend-3 ClearKey normalization (camelCase for every player).
    // Accept both the new additive fields and a legacy inline pair.
    var keyId = (row['keyId'] ?? row['key_id'] ?? '').toString().trim();
    var keyData = (row['keyData'] ?? row['key_data'] ?? '').toString().trim();
    // W-11: strict 32-hex only; never retain a malformed/mutated pair.
    final hex32 = RegExp(r'^[0-9a-fA-F]{32}$');
    if (!hex32.hasMatch(keyId) || !hex32.hasMatch(keyData)) {
      keyId = '';
      keyData = '';
    }
    row.remove('key_id');
    row.remove('key_data');
    final flaggedClearKey =
        row['hasClearKey'] == true || row['has_clearkey'] == true;
    var licenseUri = _trustedLicenseUri(
      row['clearkeyLicenseUrl'] ?? row['clearkey_license_url'],
    );
    // V2-9: license token must be the stream's own /p/<token>/ segment;
    // a mismatched token is dropped (derived below only if flagged).
    if (licenseUri != null && protected) {
      final streamSeg = uri.pathSegments;
      if (streamSeg.length < 2 ||
          licenseUri.pathSegments[1] != streamSeg[1]) {
        licenseUri = null;
      }
    }
    if (licenseUri == null && flaggedClearKey && protected) {
      licenseUri = _derivedLicenseUri(uri);
    }
    // W-11/B2-14: when the license-URL path exists, drop inline secrets
    // entirely so they are not retained in player state/clipboard/logs.
    if (licenseUri != null) {
      keyId = '';
      keyData = '';
    }
    row['keyId'] = keyId;
    row['keyData'] = keyData;
    final hasClearKey =
        (keyId.isNotEmpty && keyData.isNotEmpty) || licenseUri != null;
    row.remove('has_clearkey');
    row.remove('clearkey_license_url');
    row['hasClearKey'] = hasClearKey;
    // The license request follows the chosen stream route host.
    row['clearkeyLicenseUrl'] = licenseUri == null
        ? ''
        : (protected
                  ? licenseUri.replace(host: Uri.parse(url).host)
                  : licenseUri)
              .toString();

    // V-27: full chain Cloudflare primary -> alt -> gated Vercel (or
    // Vercel -> Cloudflare lead -> other Cloudflare when Vercel leads).
    // Explicit useVercel still gets a Cloudflare recovery route; an
    // explicit no-Vercel choice never gains a Vercel fallback.
    final otherCloudflare = cloudflareLead == cloudflarePublicBaseAlt
        ? cloudflarePublicBase
        : cloudflarePublicBaseAlt;
    final chain = relay
        ? [cloudflareLead, otherCloudflare]
        : [
            otherCloudflare,
            if (useVercel != false) vercelBackupBase,
          ];
    if (protected && (!fallbackForDrmOnly || hasClearKey)) {
      var slot = 0;
      for (final base in chain) {
        if (base == leadBase || routeKnownUnavailable(base)) continue;
        slot++;
        final fallbackUri = uri.replace(host: Uri.parse(base).host);
        final suffix = slot == 1 ? '' : '2';
        row['routeFallback${suffix}Url'] = fallbackUri.toString();
        if (licenseUri != null) {
          row['routeFallback${suffix}LicenseUrl'] = licenseUri
              .replace(host: fallbackUri.host)
              .toString();
        }
        if (slot == 2) break;
      }
    }
    output.add(row);
  }
  return output;
}

String _sourceUrl(Map<String, dynamic> source) =>
    (source['url'] ?? source['stream_url'] ?? '').toString().trim();

bool isVisiblePlaybackLine(Map<String, dynamic> source) =>
    !_relayTransports.contains(source['transport']);

