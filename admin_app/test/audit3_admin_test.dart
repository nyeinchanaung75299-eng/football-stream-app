import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:football_admin/app_theme.dart';
import 'package:football_admin/backend_endpoint.dart';
import 'package:football_admin/network_endpoints.dart';
import 'package:football_admin/widgets/secret_text.dart';
import 'package:football_admin/services/match_paging.dart';
import 'package:football_admin/services/myanmar_time.dart';

void main() {
  test('A3-1 Vercel is last even when Auth prefers it / VPN off', () {
    for (final bases in [
      publicApiBases(preferVercel: true),
      publicApiBases(followVpn: true),
    ]) {
      expect(bases.first, cloudflarePublicBase);
      expect(bases.last, vercelBackupBase);
    }
  });

  test('A3-1 known no-VPN still tries direct Auth first', () async {
    final hosts = <String>[];
    await http.runWithClient(() async {
      final result = await resolveSupabaseUrl(
        directUrl: 'https://database.example',
        publishableKey: 'test-public-key',
        vpnActive: false,
      );
      expect(result, 'https://database.example');
      expect(hosts.first, 'database.example');
      expect(hosts, isNot(contains(Uri.parse(vercelBackupBase).host)));
    }, () => MockClient((request) async {
          hosts.add(request.url.host);
          return http.Response('{"name":"GoTrue"}', 200);
        }));
  });

  test('A3-4/A3-15 secret helpers mask and detect secrets', () {
    expect(maskedUrlLabel('https://cdn.example/live/token123/index.m3u8'),
        'cdn.example/live/…');
    expect(lineHasSecret({'key_data': 'abc'}), isTrue);
    expect(lineHasSecret({'referer': 'https://x.example'}), isTrue);
    expect(lineHasSecret({'label': 'Server 1'}), isFalse);
  });

  test('Admin fonts never shrink below design size', () {
    expect(AppTheme.minTextScale, greaterThanOrEqualTo(1.15));
    expect(AppTheme.maxTextScale, lessThanOrEqualTo(1.45));
    final theme = AppTheme.light();
    expect(theme.textTheme.bodyMedium!.fontSize, greaterThanOrEqualTo(15));
    expect(theme.textTheme.bodySmall!.fontSize, greaterThanOrEqualTo(13));
    expect(theme.textTheme.labelLarge!.fontSize, greaterThanOrEqualTo(15));
  });

  testWidgets('A3-4 SecretText masks by default', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: SecretText(label: 'Key Data', value: 'deadbeef')),
    ));
    expect(find.textContaining('deadbeef'), findsNothing);
    expect(find.textContaining('saved (hidden)'), findsOneWidget);
  });

  test('A3-24/A3-36 finished-match helper is defensive', () {
    expect(adminMatchIsFinished({'is_finished': true}), isTrue);
    expect(adminMatchIsFinished({'status_short': ' ft '}), isTrue);
    expect(adminMatchIsFinished({'status_short': '1H'}), isFalse);
    expect(adminMatchIsFinished(const {}), isFalse);
  });

  test('A3-34 Myanmar label always carries MMT', () {
    expect(myanmarLabel(DateTime.utc(2026, 12, 21, 0, 0)), contains('MMT'));
  });
}
