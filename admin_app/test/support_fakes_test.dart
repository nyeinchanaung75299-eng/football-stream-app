import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  test('FakeHttpClient serves routes and records requests', () async {
    final client = FakeHttpClient({
      '/health': jsonResponse({'ok': true}),
    });
    final response = await client.get(Uri.parse('https://x.test/health'));
    expect(response.statusCode, 200);
    expect(response.body, contains('"ok":true'));
    expect(client.requests, hasLength(1));
    final missing = await client.get(Uri.parse('https://x.test/nope'));
    expect(missing.statusCode, 404);
  });

  test('FakeClock advances deterministically', () {
    final clock = FakeClock();
    final start = clock.now();
    clock.advance(const Duration(minutes: 5));
    expect(clock.now().difference(start), const Duration(minutes: 5));
  });
}
