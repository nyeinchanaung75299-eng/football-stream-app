import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../network_endpoints.dart';

/// Static, reviewed channel assets need no function invocation or relay.
bool _staticChannelAsset(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host == 'raw.githubusercontent.com' &&
    uri.userInfo.isEmpty &&
    uri.path.startsWith('/nyeinchanaung75299-eng/football-stream-app/') &&
    uri.path.contains('/public/channel-logos/') &&
    RegExp(r'\.(png|jpe?g|webp)$', caseSensitive: false).hasMatch(uri.path);

String channelLogoUrl(String value, {String? channelId}) {
  final uri = Uri.tryParse(value);
  if (uri == null) return value;
  if (_staticChannelAsset(uri)) return value;
  if ({
    Uri.parse(cloudflarePublicBase).host,
    'football-api.nyeinchanaung.ccwu.cc',
    'football-public-api.nyeinchanaung75299-eng.workers.dev',
  }.contains(uri.host)) {
    final saved = RegExp(r'^/channel-logos/([0-9a-fA-F-]{36})$')
        .firstMatch(uri.path)
        ?.group(1);
    if (saved != null)
      return independentImageUrl(
        '/channel-logos/$saved',
        version: uri.queryParameters['v'],
      );
  }
  var id = channelId;
  if ({Uri.parse(vercelBackupBase).host, Uri.parse(legacyVercelBase).host}
          .contains(uri.host) &&
      uri.path == '/api/channel-logo') {
    final nested = Uri.tryParse(
      uri.queryParameters['v'] ?? uri.queryParameters['url'] ?? '',
    );
    if (nested != null && _staticChannelAsset(nested)) return nested.toString();
    id ??= uri.queryParameters['id'];
  } else {
    // Existing provider CDNs already avoid Vercel. Keep their browser path:
    // some image providers reject server-to-server image requests.
    return value;
  }
  if (id != null && RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id)) {
    final version =
        sha256.convert(utf8.encode(value)).toString().substring(0, 24);
    return independentImageUrl('/channel-logos/$id', version: version);
  }
  return value;
}

String repositoryLogoUrl(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null) return value;
  final relay = {
    Uri.parse(vercelBackupBase).host,
    Uri.parse(legacyVercelBase).host,
    Uri.parse(cloudflarePublicBase).host,
    'football-api.nyeinchanaung.ccwu.cc',
    'football-public-api.nyeinchanaung75299-eng.workers.dev',
  };
  final id = uri.host == 'img.sofascore.com'
      ? RegExp(r'^/api/v1/team/(\d+)/image$').firstMatch(uri.path)?.group(1)
      : relay.contains(uri.host)
          ? RegExp(r'^/team-logos/(\d+)$').firstMatch(uri.path)?.group(1) ??
              (uri.path == '/api/channel-logo'
                  ? uri.queryParameters['team']
                  : null)
          : null;
  return id == null || !RegExp(r'^\d{1,12}$').hasMatch(id)
      ? channelLogoUrl(value)
      : independentImageUrl('/team-logos/$id');
}

/// Stored/editable badge identity, independent of the image delivery route.
String originalRepositoryLogoUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null || uri.scheme != 'https' || uri.userInfo.isNotEmpty) {
    return value;
  }
  const relayHosts = {
    'nca-network-backup-test.vercel.app',
    'nca25-live-relay.vercel.app',
    'football-api.nyeinchanaung.us.ci',
    'football-api.nyeinchanaung.ccwu.cc',
    'football-public-api.nyeinchanaung75299-eng.workers.dev',
  };
  String? id;
  if (relayHosts.contains(uri.host) && !uri.hasPort) {
    id = RegExp(r'^/team-logos/(\d{1,12})$').firstMatch(uri.path)?.group(1);
    if (uri.path == '/api/channel-logo') id = uri.queryParameters['team'];
  } else if (uri.host == 'woggzixprvyjnfjzsglz.supabase.co' && !uri.hasPort) {
    id = RegExp(r'^/functions/v1/viewer-network-api/team-logos/(\d{1,12})$')
        .firstMatch(uri.path)
        ?.group(1);
  }
  return id != null && RegExp(r'^\d{1,12}$').hasMatch(id)
      ? 'https://img.sofascore.com/api/v1/team/$id/image'
      : value;
}

List<String> logoCandidates(String value, {String? channelId}) {
  if (value.trim().isEmpty) return const [];
  final primary = channelId == null
      ? repositoryLogoUrl(value)
      : channelLogoUrl(value, channelId: channelId);
  final uri = Uri.tryParse(primary);
  final teamId = uri == null
      ? null
      : RegExp(r'/team-logos/(\d+)$').firstMatch(uri.path)?.group(1);
  final saved = uri == null
      ? null
      : RegExp(r'/channel-logos/([0-9a-fA-F-]{36})$')
          .firstMatch(uri.path)
          ?.group(1);
  final id = saved ?? channelId;
  return <String>{
    if (teamId != null && VpnRoute.preferRelay) '$vercelBackupBase/team-logos/$teamId',
    if (teamId != null && VpnRoute.active == true) '$cloudflarePublicBase/team-logos/$teamId',
    primary,
    if (teamId != null && VpnRoute.active == true) '$vercelBackupBase/team-logos/$teamId',
    if (teamId != null) '$cloudflarePublicBase/team-logos/$teamId',
    if (teamId != null) 'https://img.sofascore.com/api/v1/team/$teamId/image',
    if (id != null && RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id))
      independentImageUrl('/channel-logos/$id'),
    if (id != null && RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id))
      '$cloudflarePublicBase/channel-logos/$id',
  }.toList();
}
