import 'package:flutter_test/flutter_test.dart';
import 'package:nca_shared/nca_shared.dart';

void main() {
  group('redactedErrorText', () {
    test('redacts emails, query tokens and key fields', () {
      final out = redactedErrorText(
        'fail user@example.com https://x.test/?token=abc123 key_id=deadbeef',
      );
      expect(out, isNot(contains('user@example.com')));
      expect(out, isNot(contains('abc123')));
      expect(out, isNot(contains('deadbeef')));
    });

    test('keeps short readable text', () {
      expect(redactedErrorText('timeout'), 'timeout');
    });

    test('redacts JWTs and URL userinfo', () {
      final jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signature';
      final out = redactedErrorText(
        'auth $jwt via http://user:pass@host.example/path',
      );
      expect(out, isNot(contains('eyJhbGciOiJIUzI1NiJ9')));
      expect(out, isNot(contains('user:pass')));
      expect(out, contains('host.example'));
    });

    test('logCaughtError does not throw', () {
      logCaughtError('test', Exception('boom token=abc123'));
      logCaughtError('test', 'plain', StackTrace.current);
    });
  });

  group('VpnRoute', () {
    tearDown(() async {
      VpnRoute.setForTest(null);
      await VpnRoute.disposeForTest();
    });

    test('test seam applies immediately', () async {
      VpnRoute.setForTest(false);
      expect(VpnRoute.active, isFalse);
      expect(VpnRoute.preferRelay, isTrue);
    });

    test('generation bumps and changes stream fires on real change',
        () async {
      VpnRoute.setForTest(false);
      final before = VpnRoute.generation;
      final seen = <bool?>[];
      final sub = VpnRoute.changes.listen(seen.add);
      VpnRoute.debugSetActive(true);
      VpnRoute.debugSetActive(true);
      await Future<void>.delayed(Duration.zero);
      expect(VpnRoute.generation, before + 1);
      expect(seen, [true]);
      expect(VpnRoute.preferRelay, isFalse);
      await sub.cancel();
    });

    test('ready resolves without initialize', () async {
      await VpnRoute.ready;
    });
  });
}
