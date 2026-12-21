import 'dart:async';

import 'package:flutter/material.dart';

import '../viewer_language.dart';
import 'package:media_kit/media_kit.dart' as mk;

/// Native iOS video overlay. Unlike AdaptiveVideoControls, this deliberately
/// has no oversized center transport, no Previous/Next and no fake qualities.
class IOSCompactPlayerControls extends StatefulWidget {
  const IOSCompactPlayerControls({
    super.key,
    required this.player,
    required this.playing,
    required this.rate,
    required this.onRateChanged,
  });

  final mk.Player player;
  final bool playing;
  final double rate;
  final ValueChanged<double> onRateChanged;

  @override
  State<IOSCompactPlayerControls> createState() =>
      _IOSCompactPlayerControlsState();
}

class _IOSCompactPlayerControlsState extends State<IOSCompactPlayerControls> {
  double? _scrubMs;
  Duration _position = Duration.zero;
  StreamSubscription<Duration>? _positionSub;
  DateTime? _lastPositionPaint;

  @override
  void initState() {
    super.initState();
    _position = widget.player.state.position;
    // V3-32: one shared position subscription (throttled), duration is
    // read fresh on each paint instead of three StreamBuilders.
    _positionSub = widget.player.stream.position.listen((position) {
      final now = DateTime.now();
      if (_lastPositionPaint != null &&
          now.difference(_lastPositionPaint!) <
              const Duration(milliseconds: 500)) {
        return;
      }
      _lastPositionPaint = now;
      if (mounted) setState(() => _position = position);
    });
  }

  @override
  void dispose() {
    _positionSub?.cancel();
    super.dispose();
  }
  mk.Player get player => widget.player;
  bool get playing => widget.playing;
  double get rate => widget.rate;
  ValueChanged<double> get onRateChanged => widget.onRateChanged;

  String _time(Duration duration) {
    final total = duration.inSeconds.clamp(0, 999999);
    final seconds = (total % 60).toString().padLeft(2, '0');
    final minutes = ((total ~/ 60) % 60).toString().padLeft(2, '0');
    return total >= 3600 ? '${total ~/ 3600}:$minutes:$seconds' : '${total ~/ 60}:$seconds';
  }

  // Truly compact: 36dp flat controls in one 40dp row (44/52 still
  // looked big on device).
  Widget _control(IconData icon, String tooltip, VoidCallback? onPressed) =>
      IconButton(
        tooltip: tooltip,
        onPressed: onPressed,
        icon: Icon(icon, size: 18, color: Colors.white),
        padding: EdgeInsets.zero,
        style: IconButton.styleFrom(
            minimumSize: const Size(36, 36),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap),
        constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      );

  Future<void> _chooseVideo(BuildContext context) async {
    final videos = player.state.tracks.video
        .where((t) => t.id != 'auto' && t.id != 'no').toList();
    await showModalBottomSheet<void>(
      context: context, showDragHandle: true,
      builder: (sheet) => SafeArea(child: ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: Text(viewerText(context, 'Resolution', 'ရုပ်ထွက်အရည်အသွေး')),
            subtitle: Text(viewerText(context,
                'Auto is capped near 3 Mbps on iPhone for stable live playback.',
                'iPhone တွင် တည်ငြိမ်ရန် Auto ကို 3 Mbps ခန့် ကန့်သတ်ထားသည်။')),
            enabled: false,
          ),
          ListTile(
            title: Text(player.state.track.video.h != null &&
                    player.state.track.video.h! > 0
                ? 'Auto · ${player.state.track.video.h}p'
                : 'Auto (adaptive)'),
            selected: player.state.track.video.id == 'auto',
            onTap: () {
            Navigator.pop(sheet);
            unawaited(player.setVideoTrack(mk.VideoTrack.auto()));
            },
          ),
          if (videos.isEmpty)
            ListTile(title: Text(viewerText(context, 'No manual resolutions available', 'ကိုယ်တိုင်ရွေးရန် အရည်အသွေး မရှိပါ')), enabled: false),
          for (final track in videos)
            ListTile(
              title: Text(track.h != null && track.h! > 0
                  ? '${track.h}p' : (track.title ?? 'Video track')),
              selected: player.state.track.video.id == track.id,
              onTap: () {
                Navigator.pop(sheet);
                unawaited(player.setVideoTrack(track));
              },
            ),
        ],
      )),
    );
  }

  Future<void> _chooseAudio(BuildContext context) async {
    final audios = player.state.tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no').toList();
    await showModalBottomSheet<void>(
      context: context, showDragHandle: true,
      builder: (sheet) => SafeArea(child: ListView(shrinkWrap: true, children: [
        ListTile(title: Text(viewerText(context, 'Audio track', 'အသံ')), enabled: false),
        ListTile(
          title: const Text('Auto'),
          selected: player.state.track.audio.id == 'auto',
          onTap: () {
            Navigator.pop(sheet);
            unawaited(player.setAudioTrack(mk.AudioTrack.auto()));
          },
        ),
        if (audios.isEmpty)
          ListTile(title: Text(viewerText(context, 'No alternate audio tracks available', 'အခြားအသံ မရှိပါ')), enabled: false),
        for (final track in audios)
          ListTile(
            title: Text([
              track.title ?? 'Audio track',
              if (track.language != null) track.language!,
            ].join(' · ')),
            selected: player.state.track.audio.id == track.id,
            onTap: () {
              Navigator.pop(sheet);
              unawaited(player.setAudioTrack(track));
            },
          ),
      ])),
    );
  }

  Future<void> _chooseSubtitles(BuildContext context) async {
    final subtitles = player.state.tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no').toList();
    await showModalBottomSheet<void>(
      context: context, showDragHandle: true,
      builder: (sheet) => SafeArea(child: ListView(shrinkWrap: true, children: [
        ListTile(title: Text(viewerText(context, 'Subtitles', 'စာတန်းထိုး')), enabled: false),
        ListTile(
          title: Text(viewerText(context, 'Off', 'ပိတ်ရန်')),
          selected: player.state.track.subtitle.id == 'no',
          onTap: () {
            Navigator.pop(sheet);
            unawaited(player.setSubtitleTrack(mk.SubtitleTrack.no()));
          },
        ),
        if (subtitles.isEmpty)
          ListTile(title: Text(viewerText(context, 'No subtitles available', 'စာတန်းထိုး မရှိပါ')), enabled: false),
        for (final track in subtitles)
          ListTile(
            title: Text([
              track.title ?? 'Subtitle',
              if (track.language != null) track.language!,
            ].join(' · ')),
            selected: player.state.track.subtitle.id == track.id,
            onTap: () {
              Navigator.pop(sheet);
              unawaited(player.setSubtitleTrack(track));
            },
          ),
      ])),
    );
  }

  Future<void> _chooseSpeed(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context, showDragHandle: true,
      builder: (sheet) => SafeArea(child: ListView(shrinkWrap: true, children: [
        ListTile(title: Text(viewerText(context, 'Playback speed', 'ဖွင့်နှုန်း')), enabled: false),
        for (final value in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
          ListTile(
            title: Text(value == 1.0 ? viewerText(context, 'Normal • 1×', 'ပုံမှန် • 1×') : '$value×'),
            trailing: rate == value ? const Icon(Icons.check_rounded) : null,
            onTap: () {
              Navigator.pop(sheet);
              onRateChanged(value);
              unawaited(player.setRate(value));
            },
          ),
      ])),
    );
  }

  Future<void> _settings(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context, showDragHandle: true,
      builder: (sheet) => SafeArea(child: ListView(shrinkWrap: true, children: [
        ListTile(title: Text(viewerText(context, 'Player settings', 'Player ဆက်တင်များ')), enabled: false),
        ListTile(
          leading: const Icon(Icons.high_quality_rounded),
          title: Text(viewerText(context, 'Resolution', 'ရုပ်ထွက်အရည်အသွေး')),
          subtitle: Text(viewerText(context, 'Available video tracks only', 'ရနိုင်သော ဗီဒီယိုများသာ')),
          onTap: () {
            Navigator.pop(sheet);
            unawaited(_chooseVideo(context));
          },
        ),
        ListTile(
          leading: const Icon(Icons.speed_rounded),
          title: Text(viewerText(context, 'Playback speed', 'ဖွင့်နှုန်း')),
          onTap: () {
            Navigator.pop(sheet);
            unawaited(_chooseSpeed(context));
          },
        ),
        ListTile(
          leading: const Icon(Icons.subtitles_rounded),
          title: Text(viewerText(context, 'Subtitles', 'စာတန်းထိုး')),
          onTap: () {
            Navigator.pop(sheet);
            unawaited(_chooseSubtitles(context));
          },
        ),
        ListTile(
          leading: const Icon(Icons.volume_up_rounded),
          title: Text(viewerText(context, 'Audio track', 'အသံ')),
          onTap: () {
            Navigator.pop(sheet);
            unawaited(_chooseAudio(context));
          },
        ),
      ])),
    );
  }

  @override
  Widget build(BuildContext context) {
    final duration = player.state.duration;
    final seekable = duration > Duration.zero;
    return ColoredBox(
    color: const Color(0xB3000000),
    child: SizedBox(
      height: 40,
      child: Row(
        children: [
          _control(
            Icons.replay_5_rounded,
            seekable ? 'Back 5 seconds' : 'Back unavailable on this live line',
            seekable
                ? () {
                    final at = player.state.position;
                    unawaited(player.seek(Duration(
                        milliseconds:
                            (at.inMilliseconds - 5000).clamp(0, 864000000))));
                  }
                : null,
          ),
          _control(
            playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
            'Play or pause',
            () => unawaited(player.playOrPause()),
          ),
          SizedBox(width: 36, height: 36, child: TextButton(
            style: TextButton.styleFrom(padding: EdgeInsets.zero, foregroundColor: Colors.white),
            onPressed: seekable
                ? () {
                    final target =
                        player.state.position + const Duration(seconds: 15);
                    unawaited(player.seek(target > duration ? duration : target));
                  }
                : null,
            child: const Text('15s', style: TextStyle(
                fontSize: 11.5, fontWeight: FontWeight.w600)),
          )),
          Builder(builder: (context) {
            final position = _scrubMs != null
                ? Duration(milliseconds: _scrubMs!.round())
                : _position;
            final behind = seekable ? duration - position : Duration.zero;
            return Text(
                seekable
                    ? '${_time(position)} / ${_time(duration)}'
                        '${behind > const Duration(seconds: 30) ? ' · -${_time(behind)}' : ''}'
                    : '● LIVE',
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600));
          }),
          Expanded(child: Builder(builder: (context) {
              final end = duration.inMilliseconds;
              final pos = _position.inMilliseconds;
              return SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
                ),
                child: Slider(
                  // Viewer-25: scrub locally, seek once on release.
                  value: end > 0
                      ? (_scrubMs ?? pos.toDouble()).clamp(0, end).toDouble()
                      : 0,
                  max: end > 0 ? end.toDouble() : 1,
                  semanticFormatterCallback: (value) =>
                      _time(Duration(milliseconds: value.round())),
                  onChanged: end > 0
                      ? (value) => setState(() => _scrubMs = value)
                      : null,
                  onChangeEnd: end > 0
                      ? (value) {
                          setState(() => _scrubMs = null);
                          unawaited(player.seek(
                              Duration(milliseconds: value.round())));
                        }
                      : null,
                ),
              );
            },
          )),
          Builder(builder: (context) {
              final position = _position;
              final behindLive =
                  seekable && duration - position > const Duration(seconds: 30);
              if (!behindLive) return const SizedBox.shrink();
              return TextButton(
                onPressed: () => unawaited(player.seek(duration)),
                child: Text(viewerText(context, 'Back to live', 'Live သို့'),
                    style: const TextStyle(color: Colors.white, fontSize: 11.5)),
              );
            },
          ),
          _control(Icons.settings_rounded, 'Resolution, audio and speed',
              () => unawaited(_settings(context))),
        ],
      ),
    ),
    );
  }
}
