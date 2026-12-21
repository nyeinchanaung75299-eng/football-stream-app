/// Ad / pop-under guard for the Admin Stream Detector WebView.
///
/// Streaming pages commonly hijack the main frame to a shopping or ad
/// landing page (for example a Lazada "Open App" page) a moment after load,
/// which destroys the page the admin was trying to detect streams on.
/// Pop-up windows were already refused; this guard additionally:
///  * refuses main-frame and sub-frame navigation to known ad/app-promo
///    hosts, and
///  * refuses a main-frame jump to a different site when the admin did not
///    tap anything (script/meta-refresh hijack). A tapped link, a URL typed
///    into the address bar, and same-site navigation still work, as do
///    server redirects during the initial load of a typed URL.
library;

/// Host suffixes that only ever serve ads or app-install promos in this
/// context. Matched on a dot boundary, so `lazada.com.mm` matches `lazada`
/// style entries below only when listed explicitly.
const detectorBlockedHostSuffixes = <String>[
  // Shopping app-promo landings seen hijacking detector pages.
  'lazada.com',
  'lazada.com.mm',
  'lazada.co.th',
  'lazada.com.my',
  'lazada.sg',
  'lazada.vn',
  'lazada.co.id',
  'lazada.com.ph',
  'shopee.com',
  'shopee.com.mm',
  'shopee.co.th',
  'shopee.com.my',
  'shopee.sg',
  'shopee.vn',
  'shopee.co.id',
  'shopee.ph',
  'aliexpress.com',
  'temu.com',
  'play.google.com',
  'apps.apple.com',
  // Ad networks / pop-under brokers.
  'doubleclick.net',
  'googlesyndication.com',
  'googleadservices.com',
  'adservice.google.com',
  'popads.net',
  'popcash.net',
  'propellerads.com',
  'propellerclick.com',
  'exoclick.com',
  'exosrv.com',
  'juicyads.com',
  'trafficjunky.net',
  'adsterra.com',
  'hilltopads.net',
  'onclickads.net',
  'clickadu.com',
  'admaven.com',
  'mgid.com',
  'taboola.com',
  'outbrain.com',
  'revcontent.com',
  'zedo.com',
  'adnxs.com',
  'adsrvr.org',
  'smartadserver.com',
  'criteo.com',
  'criteo.net',
];

bool isDetectorBlockedHost(String host) {
  final normalized = host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  if (normalized.isEmpty) return false;
  for (final suffix in detectorBlockedHostSuffixes) {
    if (normalized == suffix || normalized.endsWith('.$suffix')) return true;
  }
  return false;
}

/// Best-effort registrable domain (last two labels, three for common
/// second-level ccTLDs such as `com.mm` / `co.th`).
String detectorSiteDomain(String host) {
  final labels = host
      .toLowerCase()
      .replaceFirst(RegExp(r'\.$'), '')
      .split('.')
      .where((label) => label.isNotEmpty)
      .toList();
  if (labels.length <= 2) return labels.join('.');
  const secondLevel = {'com', 'co', 'org', 'net', 'gov', 'edu', 'ac'};
  if (labels.last.length == 2 &&
      secondLevel.contains(labels[labels.length - 2])) {
    return labels.sublist(labels.length - 3).join('.');
  }
  return labels.sublist(labels.length - 2).join('.');
}

/// Whether a detector WebView navigation must be cancelled.
///
/// [currentHost] is the host of the page currently shown (empty/about:blank
/// before the first load). [hasGesture] is the platform tap signal and
/// [isRedirect] marks a server-side redirect.
bool shouldBlockDetectorNavigation({
  required Uri? url,
  required bool isMainFrame,
  required String currentHost,
  bool? hasGesture,
  bool? isRedirect,
}) {
  if (url == null) return true;
  final scheme = url.scheme.toLowerCase();
  if (scheme == 'about') return false;
  // intent://, market://, tel:, etc. never belong in the detector.
  if (scheme != 'http' && scheme != 'https') return true;
  if (isDetectorBlockedHost(url.host)) return true;
  if (!isMainFrame) return false;
  if (currentHost.isEmpty) return false;
  if (detectorSiteDomain(url.host) == detectorSiteDomain(currentHost)) {
    return false;
  }
  // The admin tapped a link to another site: follow it.
  if (hasGesture == true) return false;
  // A server redirect chain from the typed URL may legitimately land on a
  // mirror host; script-driven hijacks are not server redirects.
  if (isRedirect == true) return false;
  return true;
}

/// Whether a sub-resource request is an ad request that can be answered
/// with an empty response instead of loading (stops overlay scripts).
bool isDetectorBlockedResource(Uri? url) {
  if (url == null) return false;
  final scheme = url.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  return isDetectorBlockedHost(url.host);
}
