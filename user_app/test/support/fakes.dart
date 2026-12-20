import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Quality-34/Q2-22: shared test fakes -- the mocking standard for both
/// apps (no mocktail/mockito unless a concrete test needs generated
/// mocks). Prefer these over hand-rolling a new Fake/Mock class per test
/// file; extend here when a second test needs the same shape.
///
/// This file is deliberately duplicated in admin_app and user_app until
/// a shared package exists. Keep both copies byte-identical:
/// scripts/check_test_support_parity.py enforces it.

/// An [http.Client] that replies from a fixed route table and records
/// every request, so tests can assert on what was (not) called.
class FakeHttpClient extends MockClient {
  FakeHttpClient(Map<String, http.Response> routes)
      : requests = <http.Request>[],
        super((request) async {
          final response = routes[request.url.toString()] ??
              routes[request.url.path] ??
              http.Response('not found', 404);
          return response;
        }) {
    // MockClient's handler cannot see `this`; record via a wrapper below.
  }

  final List<http.Request> requests;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (request is http.Request) requests.add(request);
    return super.send(request);
  }
}

/// Convenience JSON response for [FakeHttpClient] route tables.
http.Response jsonResponse(Object body, {int statusCode = 200}) =>
    http.Response(
      jsonEncode(body),
      statusCode,
      headers: const {'content-type': 'application/json'},
    );

/// Deterministic clock for cache/TTL logic.
class FakeClock {
  FakeClock([DateTime? start]) : _now = start ?? DateTime.utc(2026, 1, 1);

  DateTime _now;

  DateTime now() => _now;

  void advance(Duration duration) => _now = _now.add(duration);
}
