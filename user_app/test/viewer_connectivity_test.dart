import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/viewer_connectivity.dart';

void main() {
  final now = DateTime(2026, 12, 19, 12);
  bool poll({Duration? ago, bool live = false, bool offline = false, bool metered = false}) =>
      shouldPollMetadata(
        now: now,
        lastPoll: ago == null ? null : now.subtract(ago),
        live: live,
        offline: offline,
        metered: metered,
      );

  test('S3 offline never polls', () {
    expect(poll(offline: true, live: true), isFalse);
    expect(poll(offline: true, ago: const Duration(hours: 1)), isFalse);
  });

  test('S3 metered throttles live to 2m and off-air to 15m (IMP-C13)', () {
    expect(poll(metered: true, live: true, ago: const Duration(minutes: 1)), isFalse);
    expect(poll(metered: true, live: true, ago: const Duration(minutes: 2)), isTrue);
    expect(poll(metered: true, ago: const Duration(minutes: 14)), isFalse);
    expect(poll(metered: true, ago: const Duration(minutes: 15)), isTrue);
  });

  test('S3 unmetered keeps live 1m cadence and off-air 10m (IMP-C13)', () {
    expect(poll(live: true, ago: const Duration(minutes: 1)), isTrue);
    expect(poll(ago: const Duration(minutes: 9)), isFalse);
    expect(poll(ago: const Duration(minutes: 10)), isTrue);
    expect(poll(), isTrue);
  });
}
