import 'network_endpoints.dart';

const _protectedPlaybackHosts = <String>{
  'football-api.nyeinchanaung.us.ci',
  'football-api.nyeinchanaung.ccwu.cc',
  'football-public-api.nyeinchanaung75299-eng.workers.dev',
  'nca-network-backup-test.vercel.app',
  'nca25-live-relay.vercel.app',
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
  for (final source in originals.isEmpty ? sources.take(1) : originals) {
    final row = Map<String, dynamic>.from(source);
    final raw = _sourceUrl(row);
    final uri = Uri.tryParse(raw);
    final protected =
        uri != null &&
        uri.scheme == 'https' &&
        uri.userInfo.isEmpty &&
        _protectedPlaybackHosts.contains(uri.host) &&
        uri.path.startsWith('/p/');
    final relay = useVercel ??
        (VpnRoute.active != null
            ? VpnRoute.preferRelay
            : preferResponseRoute && uri?.host == Uri.parse(vercelBackupBase).host);
    final url = protected
        ? uri
              .replace(
                host: Uri.parse(
                  relay ? vercelBackupBase : cloudflarePublicBase,
                ).host,
              )
              .toString()
        : raw;
    final identity = protected ? uri.replace(host: Uri.parse(cloudflarePublicBase).host).toString() : url;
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

    // Backend-3 ClearKey normalization (camelCase for every player).
    // Accept both the new additive fields and a legacy inline pair.
    final keyId = (row['keyId'] ?? row['key_id'] ?? '').toString().trim();
    final keyData = (row['keyData'] ?? row['key_data'] ?? '').toString().trim();
    if (row.containsKey('keyId') || keyId.isNotEmpty) row['keyId'] = keyId;
    if (row.containsKey('keyData') || keyData.isNotEmpty) {
      row['keyData'] = keyData;
    }
    row.remove('key_id');
    row.remove('key_data');
    final flaggedClearKey =
        row['hasClearKey'] == true || row['has_clearkey'] == true;
    var licenseUri = _trustedLicenseUri(
      row['clearkeyLicenseUrl'] ?? row['clearkey_license_url'],
    );
    if (licenseUri == null && flaggedClearKey && protected) {
      licenseUri = _derivedLicenseUri(uri);
    }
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

    if (protected &&
        useVercel == null &&
        (!fallbackForDrmOnly || hasClearKey)) {
      final fallbackUri = uri.replace(
        host: Uri.parse(relay ? cloudflarePublicBase : vercelBackupBase).host,
      );
      row['routeFallbackUrl'] = fallbackUri.toString();
      if (licenseUri != null) {
        row['routeFallbackLicenseUrl'] = licenseUri
            .replace(host: fallbackUri.host)
            .toString();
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

List<int> visiblePlaybackIndices(List<Map<String, dynamic>> sources) => [
  for (var index = 0; index < sources.length; index++)
    if (isVisiblePlaybackLine(sources[index])) index,
];
