/// Ad / pop-under guard for the Admin Stream Detector WebView.
///
/// Streaming pages commonly hijack the main frame to a shopping, gambling
/// or ad landing page (for example a Lazada "Open App" page or a 1xBet
/// mirror) a moment after load, which destroys the page the admin was
/// trying to detect streams on. Pop-up windows were already refused; this
/// guard additionally:
///  * refuses main-frame and sub-frame navigation to known ad, app-promo
///    and gambling hosts, even when the jump carries a tap gesture (an
///    invisible ad overlay steals the tap meant for the play button) or
///    arrives as a server redirect;
///  * refuses a main-frame jump to a different site when the admin did not
///    tap anything (script/meta-refresh hijack); and
///  * only honours server redirects during the initial load of the typed
///    URL, so a redirect chain cannot walk the detector onto an ad site
///    after the page has loaded.
///
/// A tapped link to an ordinary site, a URL typed into the address bar
/// (including typing one of the blocked brands on purpose), same-site
/// navigation, and the initial redirect chain of a typed URL still work.
/// Stream sniffing (m3u8/mpd) is untouched: media hosts are not blocked.
library;

/// Host suffixes that only ever serve ads or app-install promos in this
/// context. Matched on a dot boundary.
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
  'appgallery.huawei.com',
  // App-install attribution / deep-link brokers used by promo landings.
  'adjust.com',
  'appsflyer.com',
  'onelink.me',
  'app.link',
  'branch.io',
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
  'clickadilla.com',
  'admaven.com',
  'adcash.com',
  'monetag.com',
  'richads.com',
  'evadav.com',
  'pushground.com',
  'galaksion.com',
  'yllix.com',
  'revenuehits.com',
  'bidvertizer.com',
  'adnow.com',
  'mgid.com',
  'taboola.com',
  'outbrain.com',
  'revcontent.com',
  'content.ad',
  'zergnet.com',
  'engageya.com',
  'dable.io',
  'plista.com',
  'zedo.com',
  'adnxs.com',
  'adsrvr.org',
  'smartadserver.com',
  'criteo.com',
  'criteo.net',
  'openx.net',
  'pubmatic.com',
  'rubiconproject.com',
  'indexexchange.com',
  'casalemedia.com',
  'adform.net',
  'teads.tv',
  'triplelift.com',
  'sharethrough.com',
  'sovrn.com',
  'lijit.com',
  'gumgum.com',
  'media.net',
  'infolinks.com',
  'skimresources.com',
  'viglink.com',
  // Link shorteners whose only detector role is an ad interstitial hop.
  'adf.ly',
  'linkvertise.com',
  'ouo.io',
  'ouo.press',
  'exe.io',
  'shrinkme.io',
  'gplinks.in',
  'bc.vc',
  'shortest.link',
  // Gambling landings with fixed domains (brand-token mirrors below).
  'bc.game',
  'gg.bet',
  '888casino.com',
  '888poker.com',
  'pokerstars.com',
  'partypoker.com',
  'williamhill.com',
  'paddypower.com',
  'ladbrokes.com',
  'betfair.com',
  'sportsbet.io',
];

/// Gambling brand tokens. These brands rotate mirror domains constantly
/// (`1xbet.com`, `1xbet.mm`, `1x-bet-mirror.example`, `melbet123.example`),
/// so a fixed suffix list cannot keep up. A host is blocked when any label,
/// or any hyphen-separated token inside a label, is the brand itself or the
/// brand followed only by digits (`1xbet123`). Lookalikes that merely
/// contain the letters inside a longer word (`my1xbetting.example`,
/// `stakeholder.example`) do not match.
const detectorBlockedBrandTokens = <String>[
  '1xbet',
  '1x-bet',
  'melbet',
  'mostbet',
  'betwinner',
  'linebet',
  'megapari',
  'parimatch',
  'bet365',
  'betway',
  'bwin',
  'unibet',
  'betsson',
  'nordicbet',
  'betfred',
  'skybet',
  'leonbet',
  'fonbet',
  'olimpbet',
  'betboom',
  'winline',
  '22bet',
  '20bet',
  'rabona',
  'ivibet',
  '1win',
  'pinup',
  'pin-up',
  'vavada',
  'joycasino',
  'stake',
  'roobet',
  'duelbits',
  'bcgame',
  'casumo',
  'leovegas',
  'videoslots',
  'comeon',
  'rizk',
];

bool _labelMatchesBrand(String label, String brand) {
  if (label == brand) return true;
  // Brand plus mirror numbering: `1xbet123`, `melbet7`.
  if (label.startsWith(brand) &&
      RegExp(r'^\d+$').hasMatch(label.substring(brand.length))) {
    return true;
  }
  // Hyphen token inside a label: `1xbet-mirror`, `promo-melbet`.
  for (final token in label.split('-')) {
    if (token == brand) return true;
    if (token.startsWith(brand) &&
        RegExp(r'^\d+$').hasMatch(token.substring(brand.length))) {
      return true;
    }
  }
  return false;
}

bool isDetectorBlockedHost(String host) {
  final normalized = host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  if (normalized.isEmpty) return false;
  for (final suffix in detectorBlockedHostSuffixes) {
    if (normalized == suffix || normalized.endsWith('.$suffix')) return true;
  }
  final labels = normalized.split('.').where((label) => label.isNotEmpty);
  for (final label in labels) {
    for (final brand in detectorBlockedBrandTokens) {
      if (_labelMatchesBrand(label, brand)) return true;
    }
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
/// before the first load). [intendedHost] is the host of the URL the admin
/// typed (or the screen was opened with): typing a blocked brand on purpose
/// still opens it, and before the first load the intended host is the anchor
/// a hijack is measured against instead of "no page yet, allow anything".
/// [hasGesture] is the platform tap signal and [isRedirect] marks a
/// server-side redirect. [allowRedirect] is computed by the caller and is
/// only true during the initial load of a typed URL; after the page has
/// loaded, a cross-site redirect is treated as a hijack.
bool shouldBlockDetectorNavigation({
  required Uri? url,
  required bool isMainFrame,
  required String currentHost,
  String intendedHost = '',
  bool? hasGesture,
  bool? isRedirect,
  bool allowRedirect = true,
}) {
  if (url == null) return true;
  final scheme = url.scheme.toLowerCase();
  if (scheme == 'about') return false;
  // intent://, market://, tel:, etc. never belong in the detector.
  if (scheme != 'http' && scheme != 'https') return true;
  if (isDetectorBlockedHost(url.host)) {
    // The admin typed this site on purpose: open it. A hijack to the same
    // brand from any other intended site is refused even with a tap
    // gesture or a server redirect, because ad overlays steal taps and
    // redirect chains walk through tracker hops.
    final typedOnPurpose =
        intendedHost.isNotEmpty &&
        detectorSiteDomain(url.host) == detectorSiteDomain(intendedHost);
    return !typedOnPurpose;
  }
  if (!isMainFrame) return false;
  final anchorHost = currentHost.isNotEmpty ? currentHost : intendedHost;
  if (anchorHost.isEmpty) return false;
  if (detectorSiteDomain(url.host) == detectorSiteDomain(anchorHost)) {
    return false;
  }
  // The admin tapped a link to another ordinary site: follow it.
  if (hasGesture == true) return false;
  // A server redirect chain from the typed URL may legitimately land on a
  // mirror host, but only while that first load is still in flight. Once
  // the page has loaded, a cross-site redirect is an ad hop.
  if (isRedirect == true && allowRedirect) return false;
  return true;
}

/// Whether a sub-resource request is an ad request that can be answered
/// with an empty response instead of loading (stops overlay scripts).
/// Resources of a site the admin typed on purpose are left alone.
bool isDetectorBlockedResource(Uri? url, {String intendedHost = ''}) {
  if (url == null) return false;
  final scheme = url.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  if (!isDetectorBlockedHost(url.host)) return false;
  if (intendedHost.isNotEmpty &&
      detectorSiteDomain(url.host) == detectorSiteDomain(intendedHost)) {
    return false;
  }
  return true;
}
