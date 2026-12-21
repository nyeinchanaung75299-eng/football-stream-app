import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/live_feed_controller.dart';

void main() {
  test(
    'overlapping refreshes share a request and preserve the last good data',
    () async {
      var calls = 0;
      var next = Completer<List<int>>();
      final feed = LiveFeedController(() {
        calls++;
        return next.future;
      });
      final first = feed.refresh();
      expect(feed.loading, isTrue);
      expect(feed.hasData, isFalse);
      expect(identical(first, feed.refresh()), isTrue);
      expect(calls, 1);
      next.complete([1]);
      await first;
      next = Completer<List<int>>();
      final refresh = feed.refresh();
      expect(feed.data, [1]);
      next.completeError(StateError('Temporary network failure'));
      await refresh;
      expect(feed.data, [1]);
      expect(feed.error, isA<StateError>());
      next = Completer<List<int>>();
      final empty = feed.refresh();
      next.complete([]);
      await empty;
      expect(feed.hasData, isTrue);
      expect(feed.data, isEmpty);
      expect(feed.error, isNull);
      feed.dispose();
    },
  );

  test(
    'first-load failure can be retried without an unhandled future error',
    () async {
      var fail = true;
      final feed = LiveFeedController(() async {
        if (fail) throw StateError('Offline');
        return [1];
      });
      await feed.refresh();
      expect(feed.hasData, isFalse);
      expect(feed.loading, isFalse);
      expect(feed.error, isA<StateError>());
      fail = false;
      await feed.refresh();
      expect(feed.data, [1]);
      expect(feed.error, isNull);
      feed.dispose();
    },
  );

  test('failed load auto-retries with bounded backoff then recovers', () async {
    var calls = 0;
    final feed = LiveFeedController<List<int>>(
      () async {
        calls++;
        if (calls < 3) throw StateError('timeout');
        return [7];
      },
      autoRetryDelays: const [
        Duration(milliseconds: 10),
        Duration(milliseconds: 10),
        Duration(milliseconds: 10),
      ],
    );
    await feed.refresh();
    expect(feed.error, isA<StateError>());
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(calls, 3);
    expect(feed.data, [7]);
    expect(feed.error, isNull);
    feed.dispose();
  });

  test('auto-retry stops after the bounded budget', () async {
    var calls = 0;
    final feed = LiveFeedController<List<int>>(
      () async {
        calls++;
        throw StateError('offline');
      },
      autoRetryDelays: const [Duration(milliseconds: 10)],
    );
    await feed.refresh();
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(calls, 2);
    feed.dispose();
  });

  test(
    'leaving a page during loading prevents notifications after disposal',
    () async {
      final next = Completer<List<int>>();
      final feed = LiveFeedController(() => next.future);
      var notifications = 0;
      feed.addListener(() => notifications++);
      final pending = feed.refresh();
      feed.dispose();
      next.completeError(StateError('Offline'));
      await pending;
      expect(notifications, 1);
      await feed.refresh();
      expect(notifications, 1);
    },
  );

  test('auto-retry pauses while inactive and resumes when active (V9)',
      () async {
    var calls = 0;
    final feed = LiveFeedController<List<int>>(
      () async {
        calls++;
        throw StateError('offline');
      },
      autoRetryDelays: const [Duration(milliseconds: 10)],
    );
    feed.setActive(false);
    await feed.refresh();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(calls, 1);
    feed.setActive(true);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(calls, 2);
    feed.dispose();
  });

  test('V3-19 forced refresh queue is capped at one', () async {
    var calls = 0;
    var gate = Completer<List<int>>();
    final feed = LiveFeedController<List<int>>(() async {
      calls++;
      await gate.future;
      return [calls];
    });
    unawaited(feed.refresh());
    final queued1 = feed.refresh(force: true);
    final queued2 = feed.refresh(force: true);
    expect(identical(queued1, queued2), isTrue);
    gate.complete([1]);
    await queued1;
    expect(calls, 2);
    expect(feed.data, [2]);
    feed.dispose();
  });

  test('V3-7 firstSuccessOrNull: early error does not beat pending success',
      () async {
    final slow = Completer<int?>();
    final result = firstSuccessOrNull<int>([
      Future<int?>.error(StateError('edge failed')),
      slow.future,
    ]);
    slow.complete(42);
    expect(await result, 42);
    expect(
      await firstSuccessOrNull<int>([Future<int?>.value(null)]),
      isNull,
    );
    await expectLater(
      firstSuccessOrNull<int>([Future<int?>.error(StateError('x'))]),
      throwsStateError,
    );
  });
}
