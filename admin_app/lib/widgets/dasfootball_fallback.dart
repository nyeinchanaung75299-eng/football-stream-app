import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/error_logging.dart';

/// DasFootball publishes no direct MP4/HLS for Extended HL (members
/// endpoint, Gold-only download) or Full Match (Gold sign-in only), so
/// those variants cannot be imported as lines. The source page opens on
/// the Extended HL tab by default; Full Match sign-in happens there.
Uri? dasMatchPage(Map<String, dynamic> entry) {
  final uri = Uri.tryParse(entry['source_page_url']?.toString() ?? '');
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host != 'dasfootball.com' ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      !uri.path.startsWith('/match/')) return null;
  return uri;
}

Future<void> openDasSourcePage(Uri uri, void Function(String) notice) async {
  try {
    final opened = await launchUrl(uri,
        mode: LaunchMode.externalApplication, webOnlyWindowName: '_blank');
    if (!opened) notice('Could not open the DasFootball page.');
  } catch (error, stack) { logCaughtError('highlights', error, stack);
    notice('Could not open the DasFootball page.');
  }
}

Widget? extendedFullFallback(
    Map<String, dynamic> entry, void Function(String) notice) {
  final extended = entry['extended_available'] == true;
  final full = entry['full_available'] == true;
  final uri = dasMatchPage(entry);
  if ((!extended && !full) || uri == null) return null;
  final note = extended && full
      ? 'Extended HL and Full Match have no direct link to import. '
          'Extended HL plays on DasFootball; Full Match needs '
          'DasFootball Gold sign-in there.'
      : extended
          ? 'Extended HL has no direct link to import. '
              'It plays on DasFootball.'
          : 'Full Match has no direct link to import. '
              'It needs DasFootball Gold sign-in on DasFootball.';
  return Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(note, style: const TextStyle(fontSize: 12)),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        icon: const Icon(Icons.open_in_new, size: 18),
        onPressed: () => openDasSourcePage(uri, notice),
        label: Text(extended
            ? 'Open DasFootball page (Extended HL)'
            : 'Open DasFootball page (Full Match)'),
      ),
    ]),
  );
}
