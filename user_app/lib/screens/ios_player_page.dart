import 'dart:async';
import '../error_logging.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../viewer_language.dart';
import '../network_endpoints.dart';
import '../viewer_helpers.dart';
import '../viewer_preferences.dart';
import '../viewer_connectivity.dart';
import '../widgets/viewer_settings_section.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:share_plus/share_plus.dart';

import '../analytics_service.dart';
import '../native_playback_progress.dart';
import '../widgets/player_server_rail.dart';
import '../widgets/compact_stream_line_title.dart';
import '../widgets/ios_compact_player_controls.dart';

/// Native iOS playback powered by libmpv/FFmpeg through package:media_kit.
///
/// Android deliberately keeps its Media3 player. Web/Safari keeps the shared
/// browser player. This page avoids WKWebView for the iOS app so live HLS/DASH
/// playback uses native decoding, caching and A/V sync.
/// V20: accept hex, base64 and base64url 16-byte keys. Stripping
/// non-hex characters mangled base64 keys instead of decoding them.
String decodeIosCencKey(Object? value) {
  final raw = (value ?? '').toString().trim();
  if (raw.isEmpty) return '';
  final hex = raw.replaceAll(RegExp(r'[\s:-]'), '');
  if (RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(hex)) return hex.toLowerCase();
  try {
    final padded = raw.padRight(
      raw.length + (4 - raw.length % 4) % 4,
      '=',
    );
    final bytes = base64Url.decode(padded);
    if (bytes.length != 16) return '';
    return bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
  } on FormatException {
    return '';
  }
}


class IOSPlayerPage extends StatefulWidget {
  const IOSPlayerPage({
    super.key,
    required this.sources,
    required this.selectedIndex,
    required this.title,
    required this.matchId,
    this.watchTappedAtMs,
    this.startPositionSeconds = 0,
    this.scoreLabel,
    this.sourceUpdates,
    this.onClosed,
  });

  final List<Map<String, dynamic>> sources;
  final int selectedIndex;
  final String title;
  final String matchId;
  final int? watchTappedAtMs;
  final int startPositionSeconds;
  final String? scoreLabel;
  final ValueListenable<int>? sourceUpdates;
  final VoidCallback? onClosed;

  @override
  State<IOSPlayerPage> createState() => _IOSPlayerPageState();
}

class _IOSPlayerPageState extends State<IOSPlayerPage>
    with WidgetsBindingObserver {
  late final mk.Player _player;
  late final VideoController _videoController;
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final Map<int, String> _routeOverrides = {};
  // Backend-3: license URL paired with a route-fallback stream URL.
  final Map<int, String> _routeLicenseOverrides = {};
  // License JWK key (hex) by license URL, for this player session
  // only. Never persisted and never logged.
  final Map<String, String> _licenseKeyCache = {};
  final Map<int, int> _routeStage = {};
  String? _pendingRouteUrl(int index) {
    final stage = _routeStage[index] ?? 0;
    final field = stage == 0 ? 'routeFallbackUrl' : 'routeFallback2Url';
    final value = (widget.sources[index][field] ?? '').toString().trim();
    return value.isEmpty ? null : value;
  }

  bool _hasPendingRoute(int index) {
    final uri = Uri.tryParse(_pendingRouteUrl(index) ?? '');
    return uri != null &&
        uri.scheme == 'https' &&
        const {
          'football-api.nyeinchanaung.us.ci',
          'football-api.nyeinchanaung.ccwu.cc',
          'football-public-api.nyeinchanaung75299-eng.workers.dev',
          vercelBackupHost,
          legacyVercelHost,
        }.contains(uri.host);
  }

  final Set<int> _failedLines = <int>{};

  late int _selectedIndex;
  bool _opening = true;
  bool _buffering = false;
  bool _playing = false;
  bool _disposed = false;
  String? _errorText;
  Timer? _progressTimer;
  Timer? _stallTimer;
  int _playbackToken = 0;
  int _sameLineRecoveryCount = 0;
  int? _recoveryRequestedFor;
  bool _acceptProgress = false;
  bool _sawPlayingInAttempt = false;
  bool _foreground = true;
  bool _userPaused = false;
  bool _landscape = false;
  BoxFit _fitMode = BoxFit.contain;
  double _userPlaybackRate = 1.0;
  bool _controlsVisible = true;
  Timer? _controlsTimer;
  bool _controlsArmScheduled = false;
  String? _switchMessage;
  Timer? _switchTimer;
  bool _showResumePrompt = false;
  bool _controlsLocked = false; // F1#34
  bool _audioOnly = false; // F1#36
  Timer? _sleepTimer; // B1#15
  Timer? _positionSaveTimer; // F1#32
  bool _seekedToStart = false;
  double _dimAlpha = 0; // F1#33 brightness swipe overlay

  void _announce(String message) {
    if (!mounted) return;
    SemanticsService.sendAnnouncement(
        View.of(context), message, Directionality.of(context));
  }

  void _armControlsAutoHide() {
    _controlsTimer?.cancel();
    // Viewer-23: landscape is true fullscreen; chrome auto-hides.
    _controlsTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && !_opening && _errorText == null) {
        setState(() => _controlsVisible = false);
      }
    });
  }
  String get _fitLabel => _fitMode == BoxFit.contain
      ? 'Fit'
      : _fitMode == BoxFit.fill
      ? 'Full'
      : 'Zoom';
  bool get _portraitChannel =>
      widget.sources.isNotEmpty &&
      widget.sources[widget.selectedIndex
                  .clamp(0, widget.sources.length - 1)]['portraitStart'] ==
              true;
  NativePlaybackProgress? _progress;
  final Stopwatch _attemptClock = Stopwatch();
  Duration? _bufferStartedAt;
  String? _bufferPhase;

  @override
  void initState() {
    super.initState();
    if (_portraitChannel) {
      unawaited(
        SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]),
      );
    }
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _foreground = lifecycle == null || lifecycle == AppLifecycleState.resumed;
    widget.sourceUpdates?.addListener(_onSourcesUpdated);
    mk.MediaKit.ensureInitialized();

    _selectedIndex = widget.sources.isEmpty
        ? 0
        : widget.selectedIndex.clamp(0, widget.sources.length - 1);

    _player = mk.Player(
      configuration: const mk.PlayerConfiguration(
        // Large enough to absorb VPN jitter without forcing a huge startup
        // buffer. Native mpv cache controls below decide when playback begins.
        bufferSize: 24 * 1024 * 1024,
      ),
    );
    _videoController = VideoController(
      _player,
      configuration: const VideoControllerConfiguration(
        enableHardwareAcceleration: true,
        scale: 1.0,
      ),
    );
    if (widget.watchTappedAtMs case final tappedAt?) {
      unawaited(_videoController.waitUntilFirstFrameRendered.then((_) {
        if (!mounted || _disposed) return;
        final elapsed = DateTime.now().millisecondsSinceEpoch - tappedAt;
        if (elapsed < 0 || elapsed > 300000) return;
        unawaited(AnalyticsService.capture(
          'playback first frame',
          properties: {..._eventProperties(), 'tap_to_first_frame_ms': elapsed},
        ));
      }).catchError((Object e, StackTrace s) { logCaughtError('first frame analytics', e, s); }));
    }


    // F1#35 remembered aspect for this match/channel.
    final savedAspect =
        ViewerPreferences.instance.channelAspect[widget.matchId];
    if (savedAspect == 'fill') _fitMode = BoxFit.fill;
    if (savedAspect == 'zoom') _fitMode = BoxFit.cover;
    // B1#15 sleep timer from settings.
    _armSleepTimer();
    // F1#32 save highlight position periodically (local only).
    _positionSaveTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      final seconds = _player.state.position.inSeconds;
      final isHighlight = widget.sources.isNotEmpty &&
          widget.sources[_selectedIndex.clamp(0, widget.sources.length - 1)]
                  ['viewerTab'] ==
              'hl';
      if (seconds > 10 && widget.matchId.isNotEmpty && isHighlight) {
        unawaited(ViewerPreferences.instance
            .saveHighlightPosition(widget.matchId, seconds));
      }
      // F3#59 session data estimate while playing.
      if (_playing) {
        ViewerPreferences.instance.addSessionDataMb(estimateDataMb(
            seconds: 10, height: _player.state.height ?? 0));
      }
    });
    _listenToPlayer();
    if (widget.sources.isEmpty) {
      // V20: terminal error instead of an opening overlay forever.
      _opening = false;
      _errorText = 'No stream line is available for this match.';
    } else {
      unawaited(_openLine(_selectedIndex, userSelected: true));
    }
  }

  void _armSleepTimer() {
    // V2-22: interaction resets the sleep timer.
    _sleepTimer?.cancel();
    final sleepMinutes = ViewerPreferences.instance.sleepTimerMinutes;
    if (sleepMinutes <= 0) return;
    _sleepTimer = Timer(Duration(minutes: sleepMinutes), () {
      if (!_disposed) {
        _userPaused = true;
        unawaited(_player.pause());
        _announce(ViewerLanguageController.instance.choice == 'my'
            ? 'Sleep timer: playback paused. (အိပ်ချိန် timer ကြောင့် ရပ်ထားသည်)'
            : 'Sleep timer: playback paused.');
      }
    });
  }

  void _onSourcesUpdated() {
    // NativePlayer appends backup rows to this session's list. Keep the current
    // index and decoder untouched; only refresh the picker and line count.
    if (!_disposed && mounted) setState(() {});
  }

  void _listenToPlayer() {
    _subscriptions.add(
      _player.stream.playing.listen((value) {
        if (_disposed) return;
        if (_acceptProgress && (value || _sawPlayingInAttempt)) {
          if (value) _sawPlayingInAttempt = true;
          // V20: an OS background pause is not a user pause; recording it
          // as one suppresses the resume prompt on return.
          if (_foreground) _userPaused = !value;
          _syncProgressSuspension();
        }
        if (value) {
          unawaited(_player.setRate(_userPlaybackRate));
          if (!_seekedToStart && widget.startPositionSeconds > 0) {
            _seekedToStart = true;
            // V2-23: only initial finite content, never live/line switch.
            final source = widget.sources[_selectedIndex];
            final finite = source['viewerTab'] == 'hl' ||
                _sourceType(source) == 'mp4';
            final duration = _player.state.duration;
            if (finite &&
                _selectedIndex == widget.selectedIndex &&
                (duration == Duration.zero ||
                    duration.inSeconds > widget.startPositionSeconds)) {
              unawaited(_player
                  .seek(Duration(seconds: widget.startPositionSeconds)));
            }
          }
        }
        if (mounted) {
          setState(() => _playing = value);
        }
      }),
    );

    _subscriptions.add(
      _player.stream.buffering.listen((value) {
        if (_disposed || !_acceptProgress) return;
        if (mounted) setState(() => _buffering = value);
        // A buffering=false notification can precede useful media. End the
        // episode only when the media clock actually advances.
        if (value && _foreground && !_userPaused) _beginBuffering();
      }),
    );

    _subscriptions.add(
      _player.stream.position.listen((position) {
        final progress = _progress;
        if (_disposed || !_acceptProgress || progress == null || !_playing) {
          return;
        }
        final wasStarted = progress.started;
        if (!progress.observePosition(position, _attemptClock.elapsed)) return;
        _stallTimer?.cancel();
        _endBuffering();
        if (mounted && (_opening || _buffering || _errorText != null)) {
          setState(() {
            _opening = false;
            _buffering = false;
            _errorText = null;
          });
        }
        if (!wasStarted) {
          unawaited(
            AnalyticsService.capture(
              'playback started',
              properties: <String, Object>{
                ..._eventProperties(),
                'startup_ms': progress.startupElapsed!.inMilliseconds,
              },
            ),
          );
        }
      }),
    );

    _subscriptions.add(
      _player.stream.rate.listen((rate) {
        // A live stream must never drift into visibly slow playback.
        if (!_disposed && (rate - _userPlaybackRate).abs() > 0.005) {
          unawaited(_player.setRate(_userPlaybackRate));
        }
      }),
    );

    _subscriptions.add(
      _player.stream.error.listen((_) {
        if (_disposed || !_acceptProgress || !_foreground || _userPaused) {
          return;
        }
        // libmpv may report recoverable network details while its cache is
        // refilling. Give an already-playing line a brief recovery window.
        if (_progress?.started == true) {
          final token = _playbackToken;
          _stallTimer?.cancel();
          _stallTimer = Timer(const Duration(seconds: 4), () {
            if (!_disposed &&
                token == _playbackToken &&
                _foreground &&
                !_userPaused &&
                (_player.state.buffering || !_player.state.playing)) {
              unawaited(_recoverOrFallback('playback_error'));
            }
          });
          return;
        }
        unawaited(_recoverOrFallback('playback_error'));
      }),
    );

    _subscriptions.add(
      _player.stream.completed.listen((completed) {
        if (!_disposed && _acceptProgress && _foreground && completed) {
          final finite = _sourceType(widget.sources[_selectedIndex]) == 'mp4' ||
              widget.sources[_selectedIndex]['viewerTab'] == 'hl';
          if (finite) {
            // A finite file ending normally is not a failed live stream. Keep
            // the watchdog suspended until the user starts playback again.
            _userPaused = true;
            _syncProgressSuspension();
            return;
          }
          // Native completion can also set playing=false; that is not a
          // deliberate user pause and must not disable recovery.
          _userPaused = false;
          _syncProgressSuspension();
          unawaited(_recoverOrFallback('playback_ended'));
        }
      }),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final wasForeground = _foreground;
    _foreground = state == AppLifecycleState.resumed;
    if (!_foreground) _stallTimer?.cancel();
    _syncProgressSuspension();
    // Viewer-29: returning from background offers Resume / Jump to live
    // instead of silently staying paused behind the live edge.
    if (_foreground &&
        !wasForeground &&
        _progress?.started == true &&
        !_userPaused &&
        mounted) {
      setState(() {
        _showResumePrompt = true;
        _controlsVisible = true;
      });
      _announce('Paused in background. Resume or jump to live.');
    }
  }

  void _syncProgressSuspension() {
    _progress?.setSuspended(!_foreground || _userPaused, _attemptClock.elapsed);
    if (!_foreground || _userPaused) _stallTimer?.cancel();
  }

  void _beginBuffering() {
    final progress = _progress;
    if (progress == null || _bufferStartedAt != null) return;
    _bufferStartedAt = progress.activeElapsed(_attemptClock.elapsed);
    _bufferPhase = progress.started ? 'rebuffer' : 'startup';
    unawaited(
      AnalyticsService.capture(
        'playback buffering',
        properties: <String, Object>{
          ..._eventProperties(),
          'phase': _bufferPhase!,
        },
      ),
    );
  }

  void _endBuffering() {
    final progress = _progress;
    final start = _bufferStartedAt;
    if (progress == null || start == null) return;
    final elapsed = progress.activeElapsed(_attemptClock.elapsed) - start;
    unawaited(
      AnalyticsService.capture(
        'playback buffering ended',
        properties: <String, Object>{
          ..._eventProperties(),
          'phase': _bufferPhase!,
          'buffering_ms': elapsed.inMilliseconds,
        },
      ),
    );
    _bufferStartedAt = null;
    _bufferPhase = null;
  }

  Map<String, Object> _eventProperties({int? fromIndex, int? toIndex}) {
    final source = widget.sources.isEmpty
        ? const <String, dynamic>{}
        : widget.sources[_selectedIndex];
    final lineId = (source['id'] ?? source['lineId'] ?? source['line_id'] ?? '')
        .toString()
        .trim();
    final uri = Uri.tryParse((_routeOverrides[_selectedIndex] ??
        source['url'] ?? source['stream_url'] ?? '').toString().trim());
    final viewerTab = source['viewerTab']?.toString() ?? '';
    return <String, Object>{
      if (const {'live', 'live2', 'soco', 'yyzb', 'cola', 'fawa', 'channels', 'hl', 'combat'}
          .contains(viewerTab))
        'viewer_tab': viewerTab,
      if (RegExp(r'^[A-Za-z0-9_:-]{1,128}$').hasMatch(widget.matchId))
        'match_id': widget.matchId,
      'selected_index': _selectedIndex,
      'line_count': widget.sources.length,
      'stream_type': _sourceType(source),
      if (RegExp(r'^[A-Za-z0-9_:-]{1,128}$').hasMatch(lineId))
        'line_id': lineId,
      if (uri != null &&
          const {'https', 'http'}.contains(uri.scheme) &&
          uri.host.isNotEmpty)
        'route': uri.host,
      if (fromIndex != null) 'from_index': fromIndex,
      if (toIndex != null) 'to_index': toIndex,
    };
  }

  String _sourceType(Map<String, dynamic> source) {
    final declared = (source['streamType'] ?? source['stream_type'] ?? 'auto')
        .toString()
        .trim()
        .toLowerCase();
    if (declared == 'm3u8') return 'hls';
    if (declared == 'mpd') return 'dash';
    if (const {'hls', 'dash', 'mp4', 'flv'}.contains(declared)) {
      return declared;
    }

    final url = (source['url'] ?? source['stream_url'] ?? '')
        .toString()
        .toLowerCase();
    if (url.contains('.m3u8')) return 'hls';
    if (url.contains('.mpd')) return 'dash';
    if (url.contains('.mp4')) return 'mp4';
    if (url.contains('.flv')) return 'flv';
    return 'auto';
  }

  String _lineLabel(Map<String, dynamic> source, int index) {
    final label = (source['label'] ?? source['resolution'] ?? '')
        .toString()
        .trim();
    return label.isEmpty ? 'Line ${index + 1}' : shortMatchLineLabel(label);
  }

  Map<String, String> _headersFor(Map<String, dynamic> source) {
    final headers = <String, String>{};
    // V3-31: sanitise every header (CRLF/length), not only User-Agent.
    bool safeHeader(String value) =>
        value.isNotEmpty &&
        value.length <= 2048 &&
        !value.contains('\r') &&
        !value.contains('\n');
    final referer = (source['referer'] ?? '').toString().trim();
    final origin = (source['origin'] ?? '').toString().trim();
    if (safeHeader(referer) &&
        (referer.startsWith('http://') || referer.startsWith('https://'))) {
      headers['Referer'] = referer;
    }
    if (safeHeader(origin) &&
        (origin.startsWith('http://') || origin.startsWith('https://'))) {
      headers['Origin'] = origin;
    }
    final userAgent = (source['userAgent'] ?? '').toString().trim();
    if (userAgent.isNotEmpty &&
        userAgent.length <= 1024 &&
        !userAgent.contains('\r') &&
        !userAgent.contains('\n')) {
      headers['User-Agent'] = userAgent;
    }
    return headers;
  }

  String _normalizedCencKey(Map<String, dynamic> source) =>
      decodeIosCencKey(source['keyData'] ?? source['key_data']);

  /// Backend-3: mpv/FFmpeg needs the raw CENC key, so when the list
  /// no longer carries inline `key_data` the JWK is fetched from the
  /// encrypted session's license URL at play time (route-paired,
  /// cached for this player session, legacy inline key preferred).
  Future<String> _cencKeyForSource(Map<String, dynamic> source) async {
    final inline = _normalizedCencKey(source);
    if (inline.isNotEmpty) return inline;
    final rawUrl = (_routeLicenseOverrides[_selectedIndex] ??
            source['clearkeyLicenseUrl'] ??
            source['clearkey_license_url'] ??
            '')
        .toString()
        .trim();
    final uri = Uri.tryParse(rawUrl);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        !const {
          'football-api.nyeinchanaung.us.ci',
          'football-api.nyeinchanaung.ccwu.cc',
          'football-public-api.nyeinchanaung75299-eng.workers.dev',
          vercelBackupHost,
          legacyVercelHost,
        }.contains(uri.host) ||
        uri.pathSegments.length != 3 ||
        uri.pathSegments[0] != 'p' ||
        uri.pathSegments[1].isEmpty ||
        uri.pathSegments[2] != 'clearkey') {
      return '';
    }
    final cached = _licenseKeyCache[rawUrl];
    if (cached != null) return cached;
    try {
      final response = await http
          .get(uri, headers: const {'Accept': 'application/json'})
          .timeout(const Duration(seconds: 6));
      if (response.statusCode != 200) return '';
      final decoded = jsonDecode(response.body);
      final keys = decoded is Map ? decoded['keys'] : null;
      if (keys is! List || keys.isEmpty) return '';
      final candidates = keys.whereType<Map>().toList();
      if (candidates.isEmpty) return '';
      String hexOf(Object? value) {
        var encoded = (value ?? '').toString().trim();
        if (encoded.isEmpty) return '';
        encoded = encoded.padRight(
          encoded.length + (4 - encoded.length % 4) % 4,
          '=',
        );
        final bytes = base64Url.decode(encoded);
        if (bytes.length != 16) return '';
        return bytes
            .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
            .join();
      }

      // V2-21: select the JWK whose kid matches the advertised key id.
      final advertisedKid =
          decodeIosCencKey(source['keyId'] ?? source['key_id']);
      Map<String, dynamic>? chosen;
      for (final candidate in candidates) {
        final map = Map<String, dynamic>.from(candidate);
        if (advertisedKid.length != 32 ||
            hexOf(map['kid']) == advertisedKid) {
          chosen = map;
          break;
        }
      }
      if (chosen == null) return '';
      final key = hexOf(chosen['k']);
      if (key.isEmpty) return '';
      _licenseKeyCache[rawUrl] = key;
      return key;
    } catch (error) {
      // A failed license fetch (offline, expired session, bad JWK)
      // falls through to the normal line recovery/fallback path
      // instead of blocking the player. The error is not logged:
      // it can contain the session license URL. A malformed JWK is
      // deterministic, so cache the miss; network errors may retry.
      if (error is FormatException) _licenseKeyCache[rawUrl] = '';
      return '';
    }
  }

  Future<mk.NativePlayer?> _nativePlayer() async {
    try {
      await _player.handle;
      final platform = _player.platform;
      return platform is mk.NativePlayer ? platform : null;
    } catch (error, stack) {
      logCaughtError('ios_player_page', error, stack);
      return null;
    }
  }

  Future<bool> _configureForSource(
    Map<String, dynamic> source,
    int token,
  ) async {
    final native = await _nativePlayer();
    bool current() => !_disposed && token == _playbackToken;
    if (!current()) return false;
    if (native == null) return true;
    Future<bool> property(String name, String value) async {
      if (!current()) return false;
      await native.setProperty(name, value);
      return current();
    }

    // Audio-clock sync is mpv's most robust mode and prevents display timing
    // from subtly changing playback speed on mobile displays.
    for (final entry in const <String, String>{
      'video-sync': 'audio',
      'cache': 'yes',
      'cache-secs': '8',
      'cache-pause': 'yes',
      'cache-pause-wait': '1',
      'cache-pause-initial': 'yes',
      'demuxer-readahead-secs': '8',
      'demuxer-max-bytes': '24MiB',
      // Never leak format/key options from the previously selected line.
      'demuxer-lavf-format': '',
      'demuxer-lavf-o': '',
      // V20: never leak the HLS bitrate cap into DASH/MP4 lines.
      'hls-bitrate': 'no',
    }.entries) {
      if (!await property(entry.key, entry.value)) return false;
    }

    final type = _sourceType(source);
    if (type == 'hls') {
      if (!await property('demuxer-lavf-format', 'hls')) return false;
      // Prefer a stable live rendition over immediately pulling the heaviest
      // variant through a VPN. Users can still choose another server/line.
      // Data-saver default caps HLS near 1.2 Mbps; otherwise 3 Mbps.
      final lowData = ViewerPreferences.instance.dataSaver ||
          (ViewerPreferences.instance.wifiOnlyHd &&
              viewerConnectivityCached().metered);
      if (!await property(
          'hls-bitrate', lowData ? '1200000' : '3000000')) {
        return false;
      }
    } else if (type == 'dash') {
      if (!await property('demuxer-lavf-format', 'dash')) return false;
      final key = await _cencKeyForSource(source);
      if (!current()) return false;
      if (key.isNotEmpty) {
        // This key is the already-authorized per-line key supplied by Admin.
        // FFmpeg's DASH demuxer consumes it locally; it is never logged.
        if (!await property('demuxer-lavf-o', 'cenc_decryption_key=$key')) {
          return false;
        }
      }
    }
    // V-15: audio-only disables the video track (real data saving).
    if (!await property('vid', _audioOnly ? 'no' : 'auto')) return false;
    // V20: preserve the user's chosen rate across lines.
    await _player.setRate(_userPlaybackRate);
    return current();
  }

  Future<void> _openLine(
    int index, {
    bool userSelected = false,
    bool recovery = false,
  }) async {
    if (_disposed || widget.sources.isEmpty) return;
    index = index.clamp(0, widget.sources.length - 1);

    final token = ++_playbackToken;
    _progressTimer?.cancel();
    _stallTimer?.cancel();
    _acceptProgress = false;
    _sawPlayingInAttempt = false;
    _userPaused = false;
    // Faster watchdog when another line can take over; a lone line keeps
    // the patient timeout for slow Myanmar networks.
    final hasAlternative =
        _hasPendingRoute(index) || widget.sources.length > 1;
    _progress = NativePlaybackProgress(
      startupTimeout: Duration(
          seconds: _hasPendingRoute(index) ? 8 : hasAlternative ? 14 : 20),
      stallTimeout: Duration(seconds: hasAlternative ? 15 : 25),
    );
    _attemptClock
      ..reset()
      ..start();
    _bufferStartedAt = null;
    _bufferPhase = null;
    _syncProgressSuspension();
    // Arm before stop/configuration/open: any of those native awaits can hang.
    // playing=true only means mpv is unpaused, not that a frame has arrived.
    _progressTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (_disposed || token != _playbackToken) return;
      final reason = _progress?.timeoutReason(_attemptClock.elapsed);
      if (reason != null) unawaited(_recoverOrFallback(reason));
    });
    if (userSelected) {
      _failedLines.clear();
      _sameLineRecoveryCount = 0;
    }

    if (mounted) {
      setState(() {
        _selectedIndex = index;
        _opening = true;
        _buffering = true;
        _playing = false;
        _errorText = null;
      });
    } else {
      _selectedIndex = index;
    }

    final source = widget.sources[index];
    final url =
        (_routeOverrides[index] ?? source['url'] ?? source['stream_url'] ?? '')
            .toString()
            .trim();
    if (url.isEmpty) {
      await _fallbackToNext('empty_source');
      return;
    }

    if (_foreground) _beginBuffering();
    unawaited(
      AnalyticsService.capture(
        recovery ? 'playback line recovery' : 'playback line selected',
        properties: _eventProperties(),
      ),
    );

    try {
      await _player.stop();
      if (_disposed || token != _playbackToken) return;
      if (!await _configureForSource(source, token)) return;

      final media = mk.Media(
        url,
        httpHeaders: _headersFor(source),
        extras: <String, dynamic>{
          'line_index': index,
          'stream_type': _sourceType(source),
        },
      );

      // open(play: true) keeps startup to one native operation.
      _acceptProgress = true;
      await _player.open(media, play: true);
      if (_disposed || token != _playbackToken) return;
    } catch (error, stack) {
      logCaughtError('ios_player_page', error, stack);
      if (!_disposed && token == _playbackToken) {
        await _recoverOrFallback('playback_error');
      }
    }
  }

  Future<void> _recoverOrFallback(String reason) async {
    if (_disposed ||
        widget.sources.isEmpty ||
        !_foreground ||
        _userPaused ||
        _recoveryRequestedFor == _playbackToken) {
      return;
    }
    // Claim this generation synchronously. A delayed error and watchdog cannot
    // both switch lines, and a stuck old open cannot disable the new deadline.
    _recoveryRequestedFor = _playbackToken;

    if (_hasPendingRoute(_selectedIndex)) {
      final stage = _routeStage[_selectedIndex] ?? 0;
      _routeStage[_selectedIndex] = stage + 1;
      _routeOverrides[_selectedIndex] = _pendingRouteUrl(_selectedIndex)!;
      final fallbackLicense = (widget.sources[_selectedIndex][
                  stage == 0
                      ? 'routeFallbackLicenseUrl'
                      : 'routeFallback2LicenseUrl'] ??
              '')
          .toString()
          .trim();
      if (fallbackLicense.isNotEmpty) {
        _routeLicenseOverrides[_selectedIndex] = fallbackLicense;
      } else {
        _routeLicenseOverrides.remove(_selectedIndex);
      }
      _sameLineRecoveryCount = 0;
      unawaited(
        AnalyticsService.capture(
          'playback route fallback',
          properties: {
            'route': Uri.tryParse(_routeOverrides[_selectedIndex] ?? '')?.host ==
                    vercelBackupHost
                ? 'vercel'
                : 'cloudflare',
          },
        ),
      );
      await _openLine(_selectedIndex, recovery: true);
      return;
    }

    if (_sameLineRecoveryCount < 1) {
      _sameLineRecoveryCount += 1;
      unawaited(
        AnalyticsService.capture(
          'playback native recovery',
          properties: <String, Object>{..._eventProperties(), 'reason': reason},
        ),
      );
      await _openLine(_selectedIndex, recovery: true);
      return;
    }

    await _fallbackToNext(reason);
  }

  int _resolutionHeight(int index) {
    final raw = (widget.sources[index]['resolution'] ?? '').toString();
    final match = RegExp(r'(\d{3,4})\s*p').firstMatch(raw) ??
        RegExp(r'^(\d{3,4})$').firstMatch(raw.trim());
    return int.tryParse(match?.group(1) ?? '') ?? 0;
  }

  // Viewer-28: rank by playable format group, then resolution, then the
  // original preference order (failed lines are already excluded).
  int _fallbackRank(int index) {
    final type = _sourceType(widget.sources[index]);
    // V3-31: HLS first on fallback (portable + adaptive on metered links).
    return switch (type) {
      'hls' => 0,
      'dash' || 'mp4' || 'auto' => 1,
      'flv' => 9,
      _ => 6,
    };
  }

  Future<void> _fallbackToNext(String reason) async {
    if (_disposed || widget.sources.isEmpty) return;

    _progressTimer?.cancel();
    _stallTimer?.cancel();
    _acceptProgress = false;
    ++_playbackToken;

    final from = _selectedIndex;
    _failedLines.add(from);
    final candidates = List<int>.generate(widget.sources.length, (i) => i)
      ..removeWhere(_failedLines.contains)
      ..sort((a, b) {
        final rank = _fallbackRank(a).compareTo(_fallbackRank(b));
        if (rank != 0) return rank;
        // Prefer a mid resolution (~720p) over the heaviest line.
        int distance(int i) {
          final h = _resolutionHeight(i);
          return h == 0 ? 360 : (h - 720).abs();
        }

        final resolution = distance(a).compareTo(distance(b));
        return resolution != 0 ? resolution : a.compareTo(b);
      });

    unawaited(
      AnalyticsService.capture(
        'playback line failed',
        properties: <String, Object>{..._eventProperties(), 'reason': reason},
      ),
    );

    if (candidates.isEmpty) {
      if (mounted) {
        setState(() {
          _opening = false;
          _buffering = false;
          _playing = false;
          _controlsVisible = true;
          _errorText = 'This stream is not stable on iPhone. Try another line.';
        });
        _announce('Playback failed. Retry or choose another line.');
      }
      return;
    }

    final next = candidates.first;
    _sameLineRecoveryCount = 0;
    // Viewer-28/4: name the failed and backup lines, visibly + announced.
    final message =
        'Line ${from + 1} failed, trying Line ${next + 1}';
    if (mounted) {
      setState(() {
        _switchMessage = message;
        _controlsVisible = true;
      });
      _announce(message);
      _switchTimer?.cancel();
      _switchTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _switchMessage = null);
      });
    }
    unawaited(
      AnalyticsService.capture(
        'playback auto fallback',
        properties: <String, Object>{
          ..._eventProperties(fromIndex: from, toIndex: next),
          'reason': reason,
        },
      ),
    );
    await _openLine(next);
  }

  Future<void> _pickLine() async {
    final visible = List<int>.generate(widget.sources.length, (i) => i);
    if (!mounted || visible.isEmpty) return;
    final colors = Theme.of(context).colorScheme;
    final picked = await showModalBottomSheet<int>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      backgroundColor: colors.surface,
      builder: (sheetContext) {
        return ListView.separated(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 20),
          itemCount: visible.length,
          separatorBuilder: (_, __) => const SizedBox(height: 5),
          itemBuilder: (_, position) {
            final index = visible[position];
            final source = widget.sources[index];
            final selected = index == _selectedIndex;
            final type = _sourceType(source);
            final name = compactStreamLineTitle(
              label: _lineLabel(source, index),
              streamType: type,
              resolution: (source['resolution'] ?? '').toString(),
              index: index,
            );
            return ListTile(
              onTap: () => Navigator.of(sheetContext).pop(index),
              selected: selected,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
              leading: Icon(
                selected
                    ? Icons.play_circle_fill_rounded
                    : Icons.play_circle_outline_rounded,
              ),
              title: Text(
                name,
                maxLines: 2,
                style: const TextStyle(
                    fontWeight: FontWeight.w800, height: 1.35),
              ),
              subtitle: Text([
                type.toUpperCase(),
                if ((source['resolution'] ?? '').toString().trim().isNotEmpty)
                  (source['resolution']).toString().trim(),
                if (_failedLines.contains(index))
                  viewerText(sheetContext, 'Failed', 'မအောင်မြင်'),
                if (selected)
                  viewerText(sheetContext, 'Current', 'လက်ရှိ'),
              ].join(' · ')),
              trailing: selected
                  ? Icon(Icons.check_rounded, color: colors.primary)
                  : null,
            );
          },
        );
      },
    );

    if (picked == null || _disposed) return;
    await _openLine(picked, userSelected: true);
  }

  Future<void> _playerMenuAction(String action) async {
    if (action == 'share_tv' || action == 'external') {
      if (widget.sources.isEmpty) return;
      final source = widget.sources[_selectedIndex];
      // V-34: current playable route; protected/header/license lines
      // are not shared raw to other apps.
      final url = (_routeOverrides[_selectedIndex] ??
              source['url'] ??
              source['stream_url'] ??
              '')
          .toString()
          .trim();
      final uri = Uri.tryParse(url);
      final protected = url.contains('/p/') ||
          (source['referer'] ?? '').toString().trim().isNotEmpty ||
          (source['origin'] ?? '').toString().trim().isNotEmpty ||
          source['hasClearKey'] == true ||
          (source['clearkeyLicenseUrl'] ?? '').toString().trim().isNotEmpty;
      if (uri == null || uri.scheme != 'https' || protected) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(viewerText(context,
                'This protected line cannot be shared or opened in another app.',
                'ဒီ protected line ကို share / အခြား app တွင် ဖွင့်မရပါ။')),
          ));
        }
        return;
      }
      if (action == 'share_tv') {
        await SharePlus.instance.share(ShareParams(
            text: url, title: widget.title, subject: widget.title));
      } else {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
      return;
    }
    if (action == 'share_tv') {
      // Cast fallback: iOS AirPlay mirroring is system-level; in-app we
      // hand the current line to the share sheet (TV apps / VLC / etc).
      // True Chromecast needs a Cast receiver + unprotected stream,
      // which tokenized/ClearKey lines are not — see docs.
      if (widget.sources.isEmpty) return;
      final url =
          (widget.sources[_selectedIndex]['url'] ?? '').toString().trim();
      final uri = Uri.tryParse(url);
      if (uri == null || uri.scheme != 'https') return;
      await SharePlus.instance.share(ShareParams(
          text: url, title: widget.title, subject: widget.title));
      return;
    }
    if (action == 'external') {
      // F1#39 external player (user explicitly chooses to leave NCA).
      if (widget.sources.isEmpty) return;
      final url =
          (widget.sources[_selectedIndex]['url'] ?? '').toString().trim();
      final uri = Uri.tryParse(url);
      if (uri == null || uri.scheme != 'https') return;
      await launchUrl(uri, mode: LaunchMode.externalApplication);
      return;
    }
    // F1#42 audio/subtitle track picker from the stream itself.
    final tracks = _player.state.tracks;
    if (!mounted) return;
    if (action == 'audio') {
      final picked = await showModalBottomSheet<mk.AudioTrack>(
        context: context,
        showDragHandle: true,
        builder: (sheet) => ListView(shrinkWrap: true, children: [
          for (final track in tracks.audio)
            ListTile(
              minTileHeight: 48,
              title: Text(track.title ?? track.language ?? track.id),
              onTap: () => Navigator.pop(sheet, track),
            ),
          if (tracks.audio.isEmpty)
            ListTile(
                title: Text(viewerText(
                    sheet, 'No audio tracks', 'အသံ track မရှိပါ'))),
        ]),
      );
      if (picked != null) await _player.setAudioTrack(picked);
    } else if (action == 'subtitle') {
      final picked = await showModalBottomSheet<mk.SubtitleTrack>(
        context: context,
        showDragHandle: true,
        builder: (sheet) => ListView(shrinkWrap: true, children: [
          for (final track in tracks.subtitle)
            ListTile(
              minTileHeight: 48,
              title: Text(track.title ?? track.language ?? track.id),
              onTap: () => Navigator.pop(sheet, track),
            ),
          if (tracks.subtitle.isEmpty)
            ListTile(
                title: Text(viewerText(
                    sheet, 'No subtitles', 'စာတန်းထိုး မရှိပါ'))),
        ]),
      );
      if (picked != null) await _player.setSubtitleTrack(picked);
    }
  }

  @override
  void dispose() {
    _controlsTimer?.cancel();
    _switchTimer?.cancel();
    _sleepTimer?.cancel();
    _positionSaveTimer?.cancel();
    final endSeconds = _player.state.position.inSeconds;
    final endIsHighlight = widget.sources.isNotEmpty &&
        widget.sources[_selectedIndex.clamp(0, widget.sources.length - 1)]
                ['viewerTab'] ==
            'hl';
    if (endSeconds > 10 && widget.matchId.isNotEmpty && endIsHighlight) {
      unawaited(ViewerPreferences.instance
          .saveHighlightPosition(widget.matchId, endSeconds));
    }
    // Restore the pre-player policy (the app itself has no orientation
    // lock, including after a portrait-only channel).
    unawaited(
        SystemChrome.setPreferredOrientations(DeviceOrientation.values));
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    widget.sourceUpdates?.removeListener(_onSourcesUpdated);
    widget.onClosed?.call();
    ++_playbackToken;
    _progressTimer?.cancel();
    _stallTimer?.cancel();
    _attemptClock.stop();
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    unawaited(_player.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    // Viewer-23: true fullscreen in landscape when chrome is hidden.
    final showChrome = !landscape || _controlsVisible || _errorText != null;
    // Rotating into landscape must also auto-hide chrome, not only taps.
    // V20: arm via post-frame, never as a build side effect.
    if (landscape &&
        _controlsVisible &&
        !_opening &&
        _errorText == null &&
        _controlsTimer?.isActive != true &&
        !_controlsArmScheduled) {
      _controlsArmScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _controlsArmScheduled = false;
        if (mounted) _armControlsAutoHide();
      });
    }
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: !showChrome
          ? null
          : AppBar(
        toolbarHeight: 40,
        leadingWidth: 40,
        leading: IconButton(
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          icon: const Icon(Icons.arrow_back_rounded, size: 19),
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        backgroundColor: const Color(0xFF0B1114),
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 0,
        title: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12.5,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
        actions: [
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(36, 36),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () {
              setState(() {
                _fitMode = _fitMode == BoxFit.contain
                    ? BoxFit.fill
                    : _fitMode == BoxFit.fill
                    ? BoxFit.cover
                    : BoxFit.contain;
              });
              unawaited(ViewerPreferences.instance.saveChannelAspect(
                  widget.matchId,
                  _fitMode == BoxFit.contain ? 'fit' : _fitMode == BoxFit.fill ? 'fill' : 'zoom'));
            },
            child: Text(
              _fitLabel,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
          IconButton(
            tooltip: viewerText(context, 'Lock controls', 'Controls lock'),
            icon: Icon(_controlsLocked
                ? Icons.lock_rounded
                : Icons.lock_open_rounded, size: 18),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(
                minimumSize: const Size(36, 36),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            onPressed: () =>
                setState(() => _controlsLocked = !_controlsLocked),
          ),
          IconButton(
            tooltip: viewerText(context, 'Audio only', 'အသံသာ'),
            icon: Icon(_audioOnly
                ? Icons.headphones_rounded
                : Icons.headphones_outlined, size: 18),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(
                minimumSize: const Size(36, 36),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            onPressed: () async {
              setState(() => _audioOnly = !_audioOnly);
              final native = await _nativePlayer();
              await native?.setProperty('vid', _audioOnly ? 'no' : 'auto');
            },
          ),
          IconButton(
            tooltip: viewerText(context, 'Report line', 'Line တိုင်ကြားရန်'),
            icon: const Icon(Icons.flag_outlined, size: 18),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(
                minimumSize: const Size(36, 36),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            onPressed: () => showReportBrokenLine(context,
                matchId: widget.matchId,
                lineId: widget.sources.isEmpty
                    ? null
                    : widget.sources[_selectedIndex]['id']?.toString()),
          ),
          PopupMenuButton<String>(
            tooltip: viewerText(context, 'Audio / subtitles / external',
                'အသံ / စာတန်း / အပြင် player'),
            icon: const Icon(Icons.more_vert_rounded, size: 18),
            padding: EdgeInsets.zero,
            onSelected: _playerMenuAction,
            itemBuilder: (menuContext) => [
              PopupMenuItem(
                  value: 'audio',
                  child: Text(viewerText(
                      menuContext, 'Audio track', 'အသံ track'))),
              PopupMenuItem(
                  value: 'subtitle',
                  child: Text(viewerText(
                      menuContext, 'Subtitles', 'စာတန်းထိုး'))),
              PopupMenuItem(
                  value: 'share_tv',
                  child: Text(viewerText(menuContext,
                      'Share to TV / other app', 'TV / အခြား app သို့ ပို့ရန်'))),
              PopupMenuItem(
                  value: 'external',
                  child: Text(viewerText(menuContext,
                      'Open in external player', 'အပြင် player ဖွင့်ရန်'))),
            ],
          ),
          IconButton(
            tooltip: _portraitChannel
                ? 'This channel is portrait only'
                : 'Rotate video',
            icon: const Icon(Icons.screen_rotation, size: 18),
            padding: EdgeInsets.zero,
            style: IconButton.styleFrom(
                minimumSize: const Size(36, 36),
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap),
            constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
            // Derive from actual orientation (no desync); respect
            // portrait-only channels.
            onPressed: _portraitChannel
                ? null
                : () {
                    _landscape = !landscape;
                    unawaited(
                      SystemChrome.setPreferredOrientations(
                        _landscape
                            ? [
                                DeviceOrientation.landscapeLeft,
                                DeviceOrientation.landscapeRight,
                              ]
                            : [DeviceOrientation.portraitUp],
                      ),
                    );
                    _armControlsAutoHide();
                  },
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: showChrome,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(
              fit: FlexFit.loose,
              child: LayoutBuilder(
                builder: (context, box) => Align(
                heightFactor: 1,
                alignment: Alignment.center,
                child: AspectRatio(
                  // Landscape fills the body box actually available
                  // (chrome/safe-area aware), not the raw screen aspect.
                  aspectRatio:
                      MediaQuery.orientationOf(context) == Orientation.portrait
                      ? ((_player.state.width ?? 0) > 0 &&
                                  (_player.state.height ?? 0) > 0 &&
                                  _player.state.height! >
                                      _player.state.width!
                              ? (_player.state.width! /
                                      _player.state.height!)
                                  .clamp(0.4, 1.0)
                              : 16 / 9)
                      : (box.maxWidth / box.maxHeight).clamp(1.2, 2.6),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (widget.sources.isNotEmpty)
                        Video(
                          controller: _videoController,
                          // Preserve the source aspect ratio. Full-bleed stretch
                          // can make faces and pitch markings look distorted.
                          fit: _fitMode,
                          fill: Colors.black,
                          controls: NoVideoControls,
                          wakelock: true,
                          pauseUponEnteringBackgroundMode: !ViewerPreferences.instance.backgroundPlay,
                          resumeUponEnteringForegroundMode: false,
                        ),
                      if (_dimAlpha > 0)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: ColoredBox(
                                color: Colors.black.withValues(alpha: _dimAlpha)),
                          ),
                        ),
                      if (_audioOnly)
                        const Positioned.fill(
                          child: ColoredBox(
                            color: Colors.black,
                            child: Center(
                              child: Icon(Icons.headphones_rounded,
                                  color: Colors.white54, size: 64),
                            ),
                          ),
                        ),
                      if (widget.scoreLabel != null &&
                          !ViewerPreferences.instance.spoilerFree)
                        Positioned(
                          top: 12,
                          left: 12,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: .7),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(widget.scoreLabel!,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w900)),
                          ),
                        ),
                      if (ViewerPreferences.instance.statsForNerds)
                        Positioned(
                          top: 12,
                          right: 12,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: .7),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '${_player.state.width ?? '-'}x${_player.state.height ?? '-'} · '
                              'line ${_selectedIndex + 1}/${widget.sources.length} · '
                              '${Uri.tryParse(_routeOverrides[_selectedIndex] ?? (widget.sources.isEmpty ? '' : (widget.sources[_selectedIndex]['url'] ?? '').toString()))?.host == vercelBackupHost ? 'backup route' : 'direct route'}',
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 11),
                            ),
                          ),
                        ),
                      Positioned.fill(
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onTap: () {
                            _armSleepTimer();
                            if (_controlsLocked) return;
                            setState(
                                () => _controlsVisible = !_controlsVisible);
                            if (_controlsVisible) _armControlsAutoHide();
                          },
                          // F1#33 vertical swipe: right = volume,
                          // left = brightness (dim overlay).
                          onVerticalDragUpdate: (details) {
                            if (_controlsLocked) return;
                            final width = MediaQuery.sizeOf(context).width;
                            if (details.globalPosition.dx > width / 2) {
                              final volume = (_player.state.volume -
                                      details.delta.dy)
                                  .clamp(0.0, 100.0);
                              unawaited(_player.setVolume(volume));
                            } else {
                              setState(() => _dimAlpha =
                                  (_dimAlpha + details.delta.dy / 400)
                                      .clamp(0.0, 0.85));
                            }
                          },
                          // F1#33 double-tap left/right seek (highlights).
                          onDoubleTapDown: (details) {
                            if (_controlsLocked) return;
                            final width =
                                MediaQuery.sizeOf(context).width;
                            final delta =
                                details.globalPosition.dx < width / 2
                                    ? const Duration(seconds: -10)
                                    : const Duration(seconds: 10);
                            final target =
                                _player.state.position + delta;
                            unawaited(_player.seek(
                                target.isNegative ? Duration.zero : target));
                          },
                        ),
                      ),
                      if (_controlsLocked)
                        Positioned(
                          bottom: 16,
                          right: 16,
                          child: IconButton.filled(
                            tooltip: viewerText(
                                context, 'Unlock controls', 'Lock ဖွင့်ရန်'),
                            icon: const Icon(Icons.lock_rounded),
                            onPressed: () =>
                                setState(() => _controlsLocked = false),
                          ),
                        ),
                      if (_switchMessage != null)
                        Positioned(
                          top: 12,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: Semantics(
                              liveRegion: true,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 8),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: .75),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(_switchMessage!,
                                    style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700)),
                              ),
                            ),
                          ),
                        ),
                      if (_showResumePrompt && _errorText == null)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 64,
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: .8),
                                borderRadius: BorderRadius.circular(16),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FilledButton(
                                    onPressed: () {
                                      setState(
                                          () => _showResumePrompt = false);
                                      unawaited(_player.play());
                                    },
                                    child: Text(viewerText(
                                        context, 'Resume', 'ဆက်ကြည့်မယ်')),
                                  ),
                                  const SizedBox(width: 8),
                                  OutlinedButton(
                                    onPressed: () {
                                      setState(
                                          () => _showResumePrompt = false);
                                      final duration = _player.state.duration;
                                      if (duration > Duration.zero) {
                                        unawaited(_player.seek(duration));
                                        unawaited(_player.play());
                                      } else {
                                        unawaited(_openLine(_selectedIndex,
                                            userSelected: true));
                                      }
                                    },
                                    child: Text(viewerText(context,
                                        'Jump to live', 'Live သို့ သွားမယ်')),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      if (_controlsVisible && !_controlsLocked)
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: IOSCompactPlayerControls(
                            player: _player,
                            playing: _playing,
                            rate: _userPlaybackRate,
                            onRateChanged: (rate) =>
                                setState(() => _userPlaybackRate = rate),
                            isLive: widget.sources.isEmpty ||
                                (_sourceType(
                                        widget.sources[_selectedIndex]) !=
                                    'mp4' &&
                                widget.sources[_selectedIndex]['viewerTab'] !=
                                    'hl'),
                          ),
                        ),
                      if (_opening || _buffering)
                        Semantics(
                          liveRegion: true,
                          label: _progress?.started == true
                              ? 'Buffering'
                              : 'Starting stream',
                          child: IgnorePointer(
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 15,
                                vertical: 11,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: .68),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2.2,
                                      color: const Color(0xFF54E6C1),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Text(
                                    _progress?.started == true
                                        ? (lastVerifiedPublicApiBase == vercelBackupBase
                                            ? viewerText(context,
                                                'Buffering on backup connection…',
                                                'အရန် ချိတ်ဆက်မှုဖြင့် စောင့်နေသည်…')
                                            : viewerText(context, 'Buffering…', 'ဗီဒီယို ခဏစောင့်ပါ…'))
                                        : viewerText(context, 'Starting stream…', 'ဗီဒီယို ဖွင့်နေပါတယ်…'),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        ),
                      if (_errorText != null)
                        Center(
                          child: Container(
                            margin: const EdgeInsets.all(24),
                            padding: const EdgeInsets.all(18),
                            constraints: const BoxConstraints(maxWidth: 420),
                            decoration: BoxDecoration(
                              color: const Color(0xFF161616),
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: Colors.white12),
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  Icons
                                      .signal_wifi_statusbar_connected_no_internet_4_rounded,
                                  color: Colors.white70,
                                  size: 34,
                                ),
                                const SizedBox(height: 12),
                                Semantics(
                                  liveRegion: true,
                                  child: Text(
                                  viewerText(context, _errorText!, 'ဗီဒီယို ဖွင့်မရပါ။ လိုင်းပြောင်းကြည့်ပါ။'),
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    height: 1.35,
                                    fontWeight: FontWeight.w700,
                                  ),
                                  ),
                                ),
                                const SizedBox(height: 14),
                                FilledButton.icon(
                                  onPressed: _pickLine,
                                  icon: const Icon(Icons.dns_rounded),
                                  label: Text(viewerText(context, 'CHOOSE ANOTHER LINE', 'အခြားလိုင်း ရွေးမယ်')),
                                ),
                                TextButton(
                                  onPressed: () => unawaited(
                                    _openLine(_selectedIndex, userSelected: true),
                                  ),
                                  child: Text(viewerText(context, 'Retry current line', 'ဒီလိုင်းကို ပြန်စမ်းမယ်')),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                ),
              ),
            ),
            if (showChrome) PlayerServerRail(
              sources: widget.sources,
              selectedIndex: _selectedIndex,
              failedIndices: _failedLines,
              loadingIndex: _opening || _buffering ? _selectedIndex : null,
              onSelected: (index) {
                unawaited(_openLine(index, userSelected: true));
              },
            ),
          ],
        ),
      ),
    );
  }
}
