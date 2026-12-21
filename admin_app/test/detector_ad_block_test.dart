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
      bool? gesture,
      bool? redirect,
    }) => shouldBlockDetectorNavigation(
      url: Uri.parse(url),
      isMainFrame: main,
      currentHost: current,
      hasGesture: gesture,
      isRedirect: redirect,
    );

    test('blocks the Lazada hijack from the screenshot', () {
      expect(block('https://www.lazada.com.mm/'), isTrue);
      expect(block('https://www.lazada.com.mm/', gesture: true), isTrue);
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
  });
}
