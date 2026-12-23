export 'viewer_connectivity_io.dart'
    if (dart.library.html) 'viewer_connectivity_web.dart';

/// S3: decide whether a background metadata poll may run.
/// - Offline: never poll (the request can only fail and burn battery).
/// - Metered (mobile data / data saver): live polls at most every
///   2 minutes, off-air catalogue polls at most every 15 minutes.
/// - Otherwise: live every minute (timer cadence), off-air every 10 (IMP-C13: no live match, poll rarely).
bool shouldPollMetadata({
  required DateTime now,
  required DateTime? lastPoll,
  required bool live,
  required bool offline,
  required bool metered,
}) {
  if (offline) return false;
  if (lastPoll == null) return true;
  final minimum = metered
      ? (live ? const Duration(minutes: 2) : const Duration(minutes: 15))
      : (live ? Duration.zero : const Duration(minutes: 10));
  return now.difference(lastPoll) >= minimum;
}
