import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/app_update_service.dart';
import 'package:football_viewer/analytics_service.dart';

void main() {
  test('GitHub Pages APK downloads stay on the reachable GitHub host', () {
    expect(
      vpnFreeUpdateUrl(
        'https://nyeinchanaung75299-eng.github.io/'
        'football-stream-app/releases/NCA-arm64-v8a-latest.apk?build=30695',
      ),
      'https://nyeinchanaung75299-eng.github.io/'
      'football-stream-app/releases/NCA-arm64-v8a-latest.apk?build=30695',
    );
  });

  test('Cloudflare release URLs fall back to the reachable GitHub host', () {
    expect(
      vpnFreeUpdateUrl(
        'https://nca.nyeinchanaung.us.ci/'
        'football-stream-app/releases/NCA-arm64-v8a-latest.apk',
      ),
      'https://nyeinchanaung75299-eng.github.io/'
      'football-stream-app/releases/NCA-arm64-v8a-latest.apk',
    );
  });

  test('non-viewer update URLs remain unchanged', () {
    const url = 'https://downloads.example.com/NCA-latest.apk';
    expect(vpnFreeUpdateUrl(url), url);
  });

  const digest = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const canonicalApk =
      'https://raw.githubusercontent.com/nyeinchanaung75299-eng/'
      'football-stream-app/feed/public/releases/NCA-arm64-v8a-latest.apk';

  test('Viewer update first checks canonical signed-release feed', () {
    expect(AppUpdateService.manifestUrls.first,
      'https://raw.githubusercontent.com/nyeinchanaung75299-eng/'
      'football-stream-app/feed/public/releases/latest.json');
  });

  test('Only the expected ARM64 Viewer APK and verified metadata are accepted', () {
    final manifest = <String, dynamic>{
      'version_name': '9.8.0',
      'build_number': 30746,
      'abi': 'arm64-v8a',
      'apk_url': canonicalApk,
      'sha256': digest,
      'size_bytes': 21350466,
    };
    expect(validViewerRelease(manifest), isTrue);
    for (final changes in <Map<String, dynamic>>[
      {'app': 'nca_admin'},
      {'abi': 'universal'},
      {'apk_url': canonicalApk.replaceFirst('raw.githubusercontent.com',
          'untrusted.example')},
      {'apk_url': canonicalApk.replaceFirst('NCA-arm64', 'NCA-admin-arm64')},
      {'apk_url': '$canonicalApk?download=1'},
      {'sha256': 'invalid'},
      {'build_number': 0},
      {'size_bytes': 0},
      {'size_bytes': 65 * 1024 * 1024},
      {'version_name': 'latest'},
    ]) {
      expect(validViewerRelease({...manifest, ...changes}), isFalse,
        reason: changes.toString());
    }
  });

  test('mandatory flag without a newer build cannot trap the user (V10)', () {
    expect(
      mandatoryUpdateApplies(
          mandatoryFlag: true, latestBuild: 100, currentBuild: 100),
      isFalse,
    );
    expect(
      mandatoryUpdateApplies(
          mandatoryFlag: true, latestBuild: 99, currentBuild: 100),
      isFalse,
    );
    expect(
      mandatoryUpdateApplies(
          mandatoryFlag: true, latestBuild: 101, currentBuild: 100),
      isTrue,
    );
    expect(
      mandatoryUpdateApplies(
          mandatoryFlag: false, latestBuild: 101, currentBuild: 100),
      isFalse,
    );
  });
  test('V13 size cap allows a 51MB APK but not 65MB', () {
    final manifest = <String, dynamic>{
      'version_name': '9.9.0',
      'build_number': 40000,
      'abi': 'arm64-v8a',
      'apk_url': canonicalApk,
      'sha256': digest,
      'size_bytes': 51 * 1024 * 1024,
    };
    expect(validViewerRelease(manifest), isTrue);
  });

  test('V13 ABI mismatch is detected, arm64 is not', () {
    final manifest = <String, dynamic>{
      'version_name': '9.9.0',
      'build_number': 40000,
      'abi': 'armeabi-v7a',
      'apk_url': canonicalApk.replaceFirst('arm64-v8a', 'armeabi-v7a'),
      'sha256': digest,
      'size_bytes': 21350466,
    };
    expect(viewerReleaseAbiMismatch(manifest), isTrue);
    expect(
      viewerReleaseAbiMismatch({...manifest, 'abi': 'arm64-v8a'}),
      isFalse,
    );
  });

  test('V13 release notes are URL-stripped and capped', () {
    expect(
      sanitiseReleaseNotes('Fixes https://evil.example/x now'),
      'Fixes now',
    );
    expect(sanitiseReleaseNotes('a' * 600).length, 500);
  });

  test('V16 analytics route properties become classes, never hostnames', () {
    expect(AnalyticsService.routeClass('https://x.vercel.app/p?t=1'), 'vercel');
    expect(
      AnalyticsService.routeClass('football-api.nyeinchanaung.us.ci'),
      'cloudflare',
    );
    expect(AnalyticsService.routeClass('cdn.example.com'), 'direct');
    final clean = AnalyticsService.sanitiseProperties({
      'route': 'https://secret-host.example/path?token=1',
      'count': 3,
    });
    expect(clean, {'route_class': 'direct', 'count': 3});
  });
}
