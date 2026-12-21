import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/services/detector_ad_block.dart';

void main() {
  group('isDetectorBlockedHost', () {
    test('blocks shopping app-promo and ad hosts on dot boundaries', () {
      expect(isDetectorBlockedHost('www.lazada.com.mm'), isTrue);
      expect(isDetectorBlockedHost('lazada.com'), isTrue);
      expect(isDetectorBlockedHost('shopee.com.mm'), isTrue);
      expect(isDetectorBlockedHost('pagead2.googlesyndication.com'), isTrue);
      expect(isDetectorBlockedHost('play.google.com'), isTrue);
    });

    test('does not block lookalike or stream hosts', () {
      expect(isDetectorBlockedHost('notlazada.com'), isFalse);
      expect(isDetectorBlockedHost('lazada.com.evil.example'), isFalse);
      expect(isDetectorBlockedHost('tflix.su'), isFalse);
      expect(isDetectorBlockedHost('roxiestreams.su'), isFalse);
      expect(isDetectorBlockedHost(''), isFalse);
    });

    test('blocks gambling brands and their rotating mirrors', () {
      expect(isDetectorBlockedHost('1xbet.com'), isTrue);
      expect(isDetectorBlockedHost('www.1xbet.com.mm'), isTrue);
      expect(isDetectorBlockedHost('1xbet.mm'), isTrue);
      expect(isDetectorBlockedHost('1x-bet.example'), isTrue);
      expect(isDetectorBlockedHost('1xbet123.example'), isTrue);
      expect(isDetectorBlockedHost('1xbet-mirror.example'), isTrue);
      expect(isDetectorBlockedHost('promo.melbet.example'), isTrue);
      expect(isDetectorBlockedHost('mostbet7.example'), isTrue);
      expect(isDetectorBlockedHost('bet365.com'), isTrue);
      expect(isDetectorBlockedHost('stake.com'), isTrue);
      expect(isDetectorBlockedHost('bc.game'), isTrue);
    });

    test('gambling brand matching keeps lookalikes and media hosts', () {
      expect(isDetectorBlockedHost('my1xbetting.example'), isFalse);
      expect(isDetectorBlockedHost('stakeholder.example'), isFalse);
      expect(isDetectorBlockedHost('betting-news.example'), isFalse);
      expect(isDetectorBlockedHost('otte.cache.aiv-cdn.net'), isFalse);
      expect(isDetectorBlockedHost('cdn.example.net'), isFalse);
    });
  });

  group('detectorSiteDomain', () {
    test('collapses subdomains and second-level ccTLDs', () {
      expect(detectorSiteDomain('watch.tflix.su'), 'tflix.su');
      expect(detectorSiteDomain('www.lazada.com.mm'), 'lazada.com.mm');
      expect(detectorSiteDomain('a.b.example.co.th'), 'example.co.th');
      expect(detectorSiteDomain('localhost'), 'localhost');
    });
  });

  group('shouldBlockDetectorNavigation', () {
    bool block(
      String url, {
      bool main = true,
      String current = 'tflix.su',
      String intended = 'tflix.su',
      bool? gesture,
      bool? redirect,
      bool allowRedirect = true,
    }) => shouldBlockDetectorNavigation(
      url: Uri.parse(url),
      isMainFrame: main,
      currentHost: current,
      intendedHost: intended,
      hasGesture: gesture,
      isRedirect: redirect,
      allowRedirect: allowRedirect,
    );

    test('blocks the Lazada hijack from the screenshot', () {
      expect(block('https://www.lazada.com.mm/'), isTrue);
      expect(block('https://www.lazada.com.mm/', gesture: true), isTrue);
    });

    test('blocks the 1xBet hijack from the screenshot however it arrives', () {
      // Script jump, stolen tap on an invisible overlay, and a server
      // redirect chain all land on the gambling mirror: all refused.
      expect(block('https://1xbet.com.mm/'), isTrue);
      expect(block('https://1xbet.com.mm/', gesture: true), isTrue);
      expect(block('https://1xbet123.example/', redirect: true), isTrue);
      expect(
        block('https://1x-bet.example/', gesture: true, redirect: true),
        isTrue,
      );
      // Even before the first page finished loading (no current page yet,
      // only the typed URL as anchor).
      expect(block('https://1xbet.com/', current: ''), isTrue);
      expect(block('https://ads.example.net/landing', current: ''), isTrue);
    });

    test('typing a blocked brand on purpose still opens it', () {
      expect(
        block(
          'https://1xbet.com.mm/sport',
          current: '',
          intended: '1xbet.com.mm',
        ),
        isFalse,
      );
      expect(
        block(
          'https://www.lazada.com.mm/',
          current: '',
          intended: 'lazada.com.mm',
        ),
        isFalse,
      );
    });

    test('redirects are only honoured during the initial load', () {
      expect(block('https://mirror.example/watch', redirect: true), isFalse);
      expect(
        block(
          'https://tracker.example/hop',
          redirect: true,
          allowRedirect: false,
        ),
        isTrue,
      );
    });

    test('blocks script-driven main-frame jump to another site', () {
      expect(block('https://ads.example.net/landing'), isTrue);
      expect(block('https://ads.example.net/landing', gesture: false), isTrue);
    });

    test('allows tapped links, redirects, same-site and first load', () {
      expect(block('https://other.example/watch', gesture: true), isFalse);
      expect(block('https://mirror.example/watch', redirect: true), isFalse);
      expect(block('https://player.tflix.su/embed/1'), isFalse);
      expect(block('https://tflix.su/watch/x', current: ''), isFalse);
      expect(block('about:blank'), isFalse);
    });

    test('blocks non-http schemes and ad sub-frames, allows embed frames', () {
      expect(block('intent://open#Intent;scheme=lazada;end'), isTrue);
      expect(block('market://details?id=com.lazada'), isTrue);
      expect(
        block('https://googleads.g.doubleclick.net/pagead', main: false),
        isTrue,
      );
      expect(block('https://player.example.net/embed/1', main: false), isFalse);
    });
  });

  test('isDetectorBlockedResource only matches ad http(s) resources', () {
    expect(
      isDetectorBlockedResource(
        Uri.parse('https://pagead2.googlesyndication.com/pagead/js/ads.js'),
      ),
      isTrue,
    );
    expect(
      isDetectorBlockedResource(Uri.parse('https://tflix.su/player.js')),
      isFalse,
    );
    expect(isDetectorBlockedResource(Uri.parse('data:text/plain,x')), isFalse);
    expect(isDetectorBlockedResource(null), isFalse);
    // Gambling overlay scripts are starved too, but a site typed on
    // purpose keeps its own resources, and stream media is untouched.
    expect(
      isDetectorBlockedResource(
        Uri.parse('https://1xbet123.example/overlay.js'),
        intendedHost: 'tflix.su',
      ),
      isTrue,
    );
    expect(
      isDetectorBlockedResource(
        Uri.parse('https://1xbet.com.mm/app.js'),
        intendedHost: '1xbet.com.mm',
      ),
      isFalse,
    );
    expect(
      isDetectorBlockedResource(
        Uri.parse('https://cdn.example.net/live/stream.m3u8'),
        intendedHost: 'tflix.su',
      ),
      isFalse,
    );
  });
}
