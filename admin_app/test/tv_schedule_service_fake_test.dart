import 'package:flutter_test/flutter_test.dart';

import 'package:football_admin/services/tv_schedule_service.dart';

import 'support/fakes.dart';

// Quality-34: shared FakeHttpClient/jsonResponse instead of a hand-rolled
// per-file fake. Also covers TvScheduleService's base fallback behaviour.
void main() {
  setUp(TvScheduleService.resetForTest);
  test('load parses the guide from the first reachable base', () async {
    final client = FakeHttpClient({
      '/tv-schedule': jsonResponse({
        'timezone': 'Asia/Yangon',
        'updated_at': '2026-12-19T00:00:00Z',
        'sources': [
          {'name': 'uk', 'ok': true},
          {'name': 'mx', 'ok': false},
        ],
        'channels': [
          {
            'id': 'ch-1',
            'name': 'Test Sports',
            'category': 'Sports',
            'image_url': '',
            'matchedEPG': true,
            'region': 'mm',
            'programmes': [
              {
                'start': 1797667200000,
                'end': 1797674400000,
                'title': 'Alpha vs Beta',
                'subtitle': '',
                'description': '',
              },
            ],
          },
          {'id': '', 'name': 'Dropped'},
        ],
      }),
    });
    final service = TvScheduleService(
      httpClient: client,
      apiBases: const ['https://api.example'],
    );
    final guide = await service.load(now: DateTime.utc(2026, 12, 19));
    expect(guide.channels, hasLength(1));
    expect(guide.channels.single.name, 'Test Sports');
    expect(guide.channels.single.programmes.single.title, 'Alpha vs Beta');
    expect(guide.totalSources, 2);
    expect(guide.onlineSources, 1);
    expect(client.requests, hasLength(1));
    expect(client.requests.single.url.path, '/tv-schedule');
    expect(client.requests.single.url.queryParameters['days'], '3');
  });

  test('load falls through to the next base on HTTP failure', () async {
    final client = FakeHttpClient({
      'https://down.example/tv-schedule?date=2026-12-19&days=3':
          jsonResponse({'error': 'down'}, statusCode: 503),
      '/tv-schedule': jsonResponse({'channels': []}),
    });
    final service = TvScheduleService(
      httpClient: client,
      apiBases: const ['https://down.example', 'https://api.example'],
    );
    final guide = await service.load(now: DateTime.utc(2026, 12, 19));
    expect(guide.channels, isEmpty);
    expect(client.requests, hasLength(2));
  });
}
