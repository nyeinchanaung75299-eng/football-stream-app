import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/dvr_window.dart';
import 'package:football_viewer/home_widget_bridge.dart';
import 'package:football_viewer/voice_search.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('live replay / DVR window', () {
    test('non-seekable live line is LIVE with no fake replay', () {
      final dvr = DvrWindow.from(
        duration: Duration.zero,
        position: Duration.zero,
        isLive: true,
      );
      expect(dvr.seekable, isFalse);
      expect(dvr.label, '● LIVE');
      expect(dvr.showBackToLive, isFalse);
    });

    test('tiny window is jitter, not replay', () {
      final dvr = DvrWindow.from(
        duration: const Duration(seconds: 12),
        position: const Duration(seconds: 10),
        isLive: true,
        windowSeekable: true,
      );
      expect(dvr.seekable, isFalse);
    });

    test('DVR window reports behind-live and clamps seeks', () {
      final dvr = DvrWindow.from(
        duration: const Duration(hours: 2),
        position: const Duration(hours: 1, minutes: 47, seconds: 26),
        isLive: true,
      );
      expect(dvr.seekable, isTrue);
      expect(dvr.behindLive, const Duration(minutes: 12, seconds: 34));
      expect(dvr.label, '-12:34');
      expect(dvr.showBackToLive, isTrue);
      expect(dvr.rewindTarget(),
          const Duration(hours: 1, minutes: 47, seconds: 21));
      // Forward never overshoots the live edge.
      final edge = DvrWindow.from(
        duration: const Duration(hours: 2),
        position: const Duration(hours: 1, minutes: 59, seconds: 50),
        isLive: true,
      );
      expect(edge.forwardTarget(), const Duration(hours: 2));
      expect(edge.label, '● LIVE');
      expect(edge.showBackToLive, isFalse);
    });

    test('VOD/highlights keep position / duration label', () {
      final dvr = DvrWindow.from(
        duration: const Duration(minutes: 10),
        position: const Duration(minutes: 3, seconds: 5),
        isLive: false,
      );
      expect(dvr.label, '3:05 / 10:00');
      expect(dvr.behindLive, Duration.zero);
    });
  });

  group('voice search', () {
    test('transcript cleanup strips punctuation and whitespace', () {
      expect(VoiceSearch.cleanTranscript('  Arsenal. '), 'Arsenal');
      expect(VoiceSearch.cleanTranscript('man   united!'), 'man united');
      expect(VoiceSearch.cleanTranscript(''), isNull);
      expect(VoiceSearch.cleanTranscript(null), isNull);
      expect(VoiceSearch.cleanTranscript('x' * 81), isNull);
    });

    test('recognize passes locale and cleans result', () async {
      String? seenLocale;
      VoiceSearch.debugRecognizer = (locale) async {
        seenLocale = locale;
        return 'Chelsea.';
      };
      addTearDown(() => VoiceSearch.debugRecognizer = null);
      expect(await VoiceSearch.recognize(burmese: true), 'Chelsea');
      expect(seenLocale, 'my-MM');
      expect(await VoiceSearch.recognize(burmese: false), 'Chelsea');
      expect(seenLocale, 'en-US');
    });

    test('unavailable recognizer returns null, not a crash', () async {
      VoiceSearch.debugRecognizer = (_) async =>
          throw PlatformException(code: 'VOICE_UNAVAILABLE');
      addTearDown(() => VoiceSearch.debugRecognizer = null);
      expect(await VoiceSearch.recognize(burmese: false), isNull);
    });
  });

  group('home widget pick', () {
    final now = DateTime.utc(2026, 12, 22, 12);
    Map<String, dynamic> row(String id,
            {bool live = false, String? kickoff, bool finished = false}) =>
        {
          'id': id,
          'home_team': 'Home$id',
          'away_team': 'Away$id',
          'league': 'League',
          'is_live': live,
          'is_finished': finished,
          'kickoff_at': kickoff,
        };

    test('earliest live wins over upcoming', () {
      final picked = HomeWidgetBridge.pickWidgetMatch([
        row('next', kickoff: '2026-12-22T13:00:00Z'),
        row('live2', live: true, kickoff: '2026-12-22T11:30:00Z'),
        row('live1', live: true, kickoff: '2026-12-22T11:00:00Z'),
        row('done', live: true, finished: true, kickoff: '2026-12-22T10:00:00Z'),
      ], now);
      expect(picked?['id'], 'live1');
    });

    test('next kickoff when nothing live; null when empty', () {
      final picked = HomeWidgetBridge.pickWidgetMatch([
        row('later', kickoff: '2026-12-22T15:00:00Z'),
        row('soon', kickoff: '2026-12-22T13:00:00Z'),
        row('past', kickoff: '2026-12-22T09:00:00Z'),
      ], now);
      expect(picked?['id'], 'soon');
      expect(HomeWidgetBridge.pickWidgetMatch(const [], now), isNull);
      final text = HomeWidgetBridge.widgetText(null, now);
      expect(text.title, 'NCA Football');
      expect(text.matchId, '');
    });

    test('widget text marks live', () {
      final text = HomeWidgetBridge.widgetText(
          row('a', live: true, kickoff: '2026-12-22T11:00:00Z'), now);
      expect(text.title, 'Homea vs Awaya');
      expect(text.subtitle, contains('LIVE'));
      expect(text.matchId, 'a');
    });
  });

  group('native source guards (compact player / TV / voice / widget)', () {
    String read(String path) => File(path).readAsStringSync();
    final native = read('android_patch/NativePlayerActivity.kt');
    final main = read('android_patch/MainActivity.kt');
    final widget = read('android_patch/MatchWidgetProvider.kt');
    final iosControls = read('lib/widgets/ios_compact_player_controls.dart');

    test('Android player stays compact: 36dp buttons, 40dp row, 3dp seek', () {
      expect(native, contains('LinearLayout.LayoutParams(dp(36), dp(40))'));
      expect(native, contains('ViewGroup.LayoutParams.MATCH_PARENT, dp(40)'));
      expect(native, contains('setLayerHeight(layer, dp(3))'));
      expect(native, contains('setSize(dp(10), dp(10))'));
      expect(native, isNot(contains('dp(48), dp(48)')));
      expect(iosControls, contains('height: 40'));
      expect(iosControls, contains('minimumSize: const Size(36, 36)'));
      expect(iosControls, contains('trackHeight: 3'));
    });

    test('DVR uses seekable window + live-edge default position', () {
      expect(native, contains('window.isSeekable'));
      expect(native, contains('seekToDefaultPosition()'));
      expect(native, contains('Replay unavailable on this live line'));
      expect(iosControls, contains('DvrWindow.from'));
    });

    test('TV fallback is a real chooser with MIME, share is ACTION_SEND', () {
      expect(native, contains('Intent.createChooser(view'));
      expect(native, contains('application/x-mpegURL'));
      expect(native, contains('application/dash+xml'));
      expect(native, contains('Intent.ACTION_SEND'));
      expect(native, contains('No TV or external player app found'));
    });

    test('voice uses system recognizer, no RECORD_AUDIO permission', () {
      expect(main, contains('RecognizerIntent.ACTION_RECOGNIZE_SPEECH'));
      expect(main, contains('football_stream/voice_search'));
      expect(main, isNot(contains('Manifest.permission.RECORD_AUDIO')));
    });

    test('widget renders pushed text and opens the match', () {
      expect(widget, contains('R.layout.nca_match_widget'));
      expect(widget, contains('putExtra("matchId", matchId)'));
      expect(main, contains('football_stream/home_widget'));
      expect(main, contains('MatchWidgetProvider.refreshAll'));
    });
  });
}
