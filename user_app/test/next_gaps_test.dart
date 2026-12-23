import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/line_report_service.dart';
import 'package:football_viewer/viewer_helpers.dart';

void main() {
  group('checklist 60 HD-on-metered guard', () {
    test('warns only for HD on metered with setting on', () {
      expect(
        shouldWarnHdOnMetered(
            warnEnabled: true, metered: true, resolution: '1080p'),
        isTrue,
      );
      expect(
        shouldWarnHdOnMetered(
            warnEnabled: true, metered: true, resolution: '480p'),
        isFalse,
      );
      expect(
        shouldWarnHdOnMetered(
            warnEnabled: true, metered: false, resolution: '1080p'),
        isFalse,
      );
      expect(
        shouldWarnHdOnMetered(
            warnEnabled: false, metered: true, resolution: '1080p'),
        isFalse,
      );
      expect(lineHeight('Server 1 • 720'), 720);
      expect(lineHeight(null), 0);
    });
  });

  group('checklist 15 line report payload', () {
    test('uuid ids travel as ids, no URL/key fields', () {
      final payload = lineReportPayload({
        'category': 'buffering',
        'matchId': '123E4567-E89B-12D3-A456-426614174000',
        'at': '2026-12-21T00:00:00Z',
      });
      expect(payload, {
        'category': 'buffering',
        'match_id': '123e4567-e89b-12d3-a456-426614174000',
      });
    });

    test('non-uuid id becomes a URL-free target_key', () {
      final payload = lineReportPayload({
        'category': 'not_opening',
        'matchId': 'soco:room/42?token=secret',
      });
      expect(payload?['target_key'], 'soco:room-42-token-secret');
      expect(payload.toString(), isNot(contains('/')));
    });

    test('invalid category or missing target is dropped', () {
      expect(lineReportPayload({'category': 'spam', 'matchId': 'x'}), isNull);
      expect(lineReportPayload({'category': 'buffering'}), isNull);
    });
  });
}
