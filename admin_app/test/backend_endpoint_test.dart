import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:football_admin/backend_endpoint.dart';
import 'package:football_admin/network_endpoints.dart';

void main() {
  test('Cloudflare first for public data, Vercel retained as fallback', () {
    final bases = publicApiBases(primary: 'https://football-api.example/');
    expect(bases.first, 'https://football-api.example');
    expect(bases.last, vercelBackupBase);
    expect(bases.toSet().length, bases.length);
  });

  test(
    'a fast rejected health response cannot beat a healthy backend',
    () async {
      await http.runWithClient(
        () async {
          final result = await resolveSupabaseUrl(
            directUrl: 'https://database.example',
            publishableKey: 'test-public-key',
          );
          expect(result, 'https://database.example');
        },
        () => MockClient((request) async {
          if (request.url.host == 'database.example') {
            await Future<void>.delayed(Duration.zero);
            return http.Response('{"name":"GoTrue"}', 200);
          }
          return http.Response('{}', 401);
        }),
      );
    },
  );

  test(
      'Vercel backend health enables Auth/REST when the other routes are blocked',
      () async {
    await http.runWithClient(() async {
      final result = await resolveSupabaseUrl(
          directUrl: 'https://database.example/',
          publishableKey: 'test-public-key');
      expect(result, vercelBackupBase);
      expect(usesVercelBackend, isTrue);
      // A3-1: Auth on Vercel does not reorder gateway to Vercel-first.
      expect(publicApiBases(preferVercel: usesVercelBackend).first,
          cloudflarePublicBase);
      expect(publicApiBases(preferVercel: usesVercelBackend).last,
          vercelBackupBase);
    },
        () => MockClient((request) async {
              if (request.url.host == Uri.parse(vercelBackupBase).host) {
                expect(request.url.path, '/backend-health');
                expect(request.headers['apikey'], 'test-public-key');
                return http.Response('{"name":"GoTrue","version":"v2.test"}', 200);
              }
              throw http.ClientException('Blocked fixture route');
            }));
  });

  test(
      'A healthy direct Auth route avoids an unnecessary Vercel health call',
      () async {
    await http.runWithClient(() async {
      final result = await resolveSupabaseUrl(
          directUrl: 'https://database.example/',
          publishableKey: 'test-public-key');
      expect(result, 'https://database.example');
      expect(usesVercelBackend, isFalse);
    }, () => MockClient((request) async {
      if (request.url.host == Uri.parse(vercelBackupBase).host) {
        expect(request.headers['apikey'], 'test-public-key');
        return http.Response('{"name":"GoTrue"}', 200);
      }
      if (request.url.host == 'database.example') {
        return http.Response('{"name":"GoTrue"}', 200);
      }
      throw http.ClientException('Unexpected Auth route');
    }));
  });

  test(
      'A reachable public health response cannot select an unhealthy Auth relay',
      () async {
    await http.runWithClient(() async {
      final result = await resolveSupabaseUrl(
          directUrl: 'https://database.example/',
          publishableKey: 'test-public-key');
      expect(result, 'https://database.example');
      expect(usesVercelBackend, isFalse);
    },
        () => MockClient((request) async {
              if (request.url.host == 'database.example') {
                await Future<void>.delayed(Duration.zero);
                return http.Response('{"name":"GoTrue"}', 200);
              }
              return http.Response(
                  '{"ok":true,"service":"football-public-api"}', 200);
            }));
  });

  test(
      'slow or blocked relay does not hold up a healthy direct Auth route',
      () async {
    final pendingRelay = Completer<http.Response>();
    await http.runWithClient(() async {
      final result = await resolveSupabaseUrl(
        directUrl: 'https://database.example',
        publishableKey: 'test-public-key',
      );
      expect(result, 'https://database.example');
      // A sequential selector would be stuck on the first relay forever
      // rather than resolving through the direct Auth route.
      pendingRelay.complete(http.Response('{"name":"GoTrue"}', 200));
    }, () => MockClient((request) async {
      if (request.url.host == 'database.example') {
        return http.Response('{"name":"GoTrue"}', 200);
      }
      return pendingRelay.future;
    }));
  });

  test('stale remembered route does not block another verified backend',
      () async {
    await http.runWithClient(() async {
      final resolved = await resolveSupabaseUrl(
        directUrl: 'https://database.example',
        publishableKey: 'test-public-key',
        preferredBase: vercelBackupBase,
      );
      expect(resolved, 'https://database.example');
    }, () => MockClient((request) async {
      if (request.url.host == 'database.example') {
        return http.Response('{"name":"GoTrue"}', 200);
      }
      return http.Response('{"error":"not available"}', 503);
    }));
  });

  test('a remembered Cloudflare URL is ignored for Admin Auth', () async {
    final routes = <Uri>[];
    await http.runWithClient(() async {
      final resolved = await resolveSupabaseUrl(
        directUrl: 'https://database.example',
        publishableKey: 'test-public-key',
        preferredBase: cloudflarePublicBase,
      );
      expect(resolved, vercelBackupBase);
      expect(routes, [
        Uri.parse('https://database.example/auth/v1/health'),
        Uri.parse('$vercelBackupBase/backend-health'),
      ]);
      expect(publicApiBases(), contains(cloudflarePublicBase));
    }, () => MockClient((request) async {
      routes.add(request.url);
      if (request.url.host == 'database.example') {
        return http.Response('{"error":"not available"}', 503);
      }
      return http.Response('{"name":"GoTrue"}', 200);
    }));
  });

  test(
      'All failed routes finish with the original endpoint; API lists never duplicate the backup',
      () async {
    await http.runWithClient(() async {
      final result = await resolveSupabaseUrl(
          directUrl: 'https://database.example/',
          publishableKey: 'test-public-key');
      expect(result, 'https://database.example');
    }, () => MockClient((_) async => http.Response('{}', 503)));
    final routes = publicApiBases(primary: '$vercelBackupBase/');
    expect(routes.where((base) => base == vercelBackupBase).length, 1);
  });
}
