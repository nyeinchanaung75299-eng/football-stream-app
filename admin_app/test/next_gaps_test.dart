import 'package:flutter_test/flutter_test.dart';
import 'package:football_admin/screens/viewer_notifications_page.dart';
import 'package:football_admin/widgets/dashboard_action_card.dart';

void main() {
  group('checklist 46 audience count parsing', () {
    test('accepts int, double and string counts', () {
      expect(parseAudienceCount(42), 42);
      expect(parseAudienceCount(42.0), 42);
      expect(parseAudienceCount(' 42 '), 42);
      expect(parseAudienceCount(0), 0);
    });

    test('rejects missing, negative and non-numeric counts', () {
      expect(parseAudienceCount(null), isNull);
      expect(parseAudienceCount(-1), isNull);
      expect(parseAudienceCount('many'), isNull);
    });
  });

  group('checklist 72 tool search', () {
    test('every query word must match, in any order', () {
      expect(
        dashboardCardMatches(
            'Edit & Delete Live', 'Fix match details', 'live edit'),
        isTrue,
      );
      expect(
        dashboardCardMatches('Viewer Notifications',
            'Send an announcement to viewer devices', 'viewer send'),
        isTrue,
      );
      expect(
        dashboardCardMatches('Edit & Delete Live', null, 'live channels'),
        isFalse,
      );
      expect(dashboardCardMatches('Tools', null, ''), isTrue);
    });
  });
}
