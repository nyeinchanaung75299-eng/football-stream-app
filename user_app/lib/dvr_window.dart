/// Live-replay / DVR window math shared by the iOS (media_kit) controls.
/// The Android Media3 player mirrors this logic in NativePlayerActivity
/// (dvrState/seekByMs) — keep the constants in sync.
///
/// A live line only supports replay when the stream itself exposes a
/// seekable window (HLS EXT-X-PLAYLIST-TYPE / sliding DVR playlist, DASH
/// timeShiftBufferDepth). When it does, [duration] is the window length
/// and [position] is the offset inside that window, so "behind live" is
/// duration - position. When it does not, controls must say LIVE and
/// disable seeking instead of faking a replay that stalls the player.
class DvrWindow {
  const DvrWindow({
    required this.seekable,
    required this.isLive,
    required this.duration,
    required this.position,
  });

  /// Minimum window worth offering replay for. Shorter windows are just
  /// segment jitter; seeking inside them mostly rebuffers.
  static const Duration minWindow = Duration(seconds: 20);

  /// How far behind the live edge before the "Back to live" pill shows.
  static const Duration liveEdgeTolerance = Duration(seconds: 10);

  static const Duration rewindStep = Duration(seconds: 5);
  static const Duration forwardStep = Duration(seconds: 15);

  final bool seekable;
  final bool isLive;
  final Duration duration;
  final Duration position;

  factory DvrWindow.from({
    required Duration duration,
    required Duration position,
    required bool isLive,
    bool windowSeekable = true,
  }) {
    final seekable =
        windowSeekable && duration >= minWindow && position >= Duration.zero;
    return DvrWindow(
      seekable: seekable,
      isLive: isLive,
      duration: duration < Duration.zero ? Duration.zero : duration,
      position: position < Duration.zero
          ? Duration.zero
          : (seekable && position > duration ? duration : position),
    );
  }

  /// Distance behind the live edge (zero for VOD / at the edge).
  Duration get behindLive {
    if (!isLive || !seekable) return Duration.zero;
    final behind = duration - position;
    return behind < Duration.zero ? Duration.zero : behind;
  }

  bool get atLiveEdge => behindLive <= liveEdgeTolerance;
  bool get showBackToLive => isLive && seekable && !atLiveEdge;

  /// Clamp a seek target into the DVR window. Never seek past the live
  /// edge: players stall waiting for segments that do not exist yet.
  Duration clampSeek(Duration target) {
    if (!seekable) return position;
    if (target < Duration.zero) return Duration.zero;
    if (target > duration) return duration;
    return target;
  }

  Duration rewindTarget() => clampSeek(position - rewindStep);
  Duration forwardTarget() => clampSeek(position + forwardStep);

  /// Compact one-line label: "● LIVE", "-12:34" behind live, or
  /// "12:34 / 45:00" for VOD/highlights.
  String get label {
    if (!seekable) return isLive ? '● LIVE' : formatClock(position);
    if (isLive) {
      return atLiveEdge ? '● LIVE' : '-${formatClock(behindLive)}';
    }
    return '${formatClock(position)} / ${formatClock(duration)}';
  }

  static String formatClock(Duration value) {
    final total = value.inSeconds < 0 ? 0 : value.inSeconds;
    final seconds = (total % 60).toString().padLeft(2, '0');
    final minutes = ((total ~/ 60) % 60).toString().padLeft(2, '0');
    return total >= 3600
        ? '${total ~/ 3600}:$minutes:$seconds'
        : '${total ~/ 60}:$seconds';
  }
}
