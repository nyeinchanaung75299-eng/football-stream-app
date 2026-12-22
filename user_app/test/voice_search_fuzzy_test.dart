import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/channel_match_search.dart';
import 'package:football_viewer/search_fuzzy.dart';
import 'package:football_viewer/voice_search.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const teams = [
    'Chelsea',
    'Arsenal',
    'Liverpool',
    'Manchester United',
    'Manchester City',
    'Tottenham Hotspur',
    'Real Madrid',
    'Barcelona',
    'Newcastle United',
    'Premier League',
  ];
  const channels = [
    'beIN Sports 1',
    'beIN Sports 2',
    'Premier Sports 1',
    'Sky Sports Main Event',
    'TNT Sports 1',
  ];

  group('voice aliases', () {
    test('beIN mishearings resolve to bein, not one channel', () {
      for (final heard in ['be in', 'bay in', 'bee in', 'BN', 'bein']) {
        expect(bestVoiceQuery([heard], channels), 'bein', reason: heard);
      }
      expect(bestVoiceQuery(['bay in sports'], channels), 'bein sports');
      expect(bestVoiceQuery(['bay in sports 1'], channels), 'bein sports 1');
    });

    test('club mishearings resolve through aliases', () {
      expect(bestVoiceQuery(['man you'], teams), 'manchester united');
      expect(bestVoiceQuery(['liver pool'], teams), 'liverpool');
      expect(bestVoiceQuery(['spurs'], teams), 'tottenham');
      expect(bestVoiceQuery(['barca'], teams), 'barcelona');
    });
  });

  group('fuzzy nearest match', () {
    test('chao sea finds Chelsea', () {
      expect(
        fuzzySearchScore('chao sea', 'Chelsea'),
        greaterThanOrEqualTo(fuzzySearchThreshold),
      );
      expect(bestVoiceQuery(['chao sea'], teams), 'Chelsea');
    });

    test('near misses find their team', () {
      expect(bestVoiceQuery(['arsenel'], teams), 'Arsenal');
      expect(bestVoiceQuery(['real mad red'], teams), 'real madrid');
      expect(bestVoiceQuery(['new castle'], teams), 'newcastle');
    });

    test('later alternatives win when the top guess is wrong', () {
      expect(
        bestVoiceQuery(['see sea', 'chao sea', 'chelsea'], teams),
        'Chelsea',
      );
    });

    test('unrelated speech does not invent a match', () {
      expect(bestVoiceQuery(['banana bread'], teams), 'banana bread');
      expect(
        fuzzySearchScore('banana', 'Chelsea'),
        lessThan(fuzzySearchThreshold),
      );
    });

    test('exact name still wins', () {
      expect(bestVoiceQuery(['Arsenal'], teams), 'Arsenal');
      expect(bestVoiceQuery(['premier league'], teams), 'Premier League');
    });
  });

  group('recognizer integration', () {
    test('always recognizes in en-US and uses all alternatives', () async {
      String? seenLocale;
      VoiceSearch.debugRecognizer = (locale) async {
        seenLocale = locale;
        return ['chao sea.', 'Chelsea'];
      };
      addTearDown(() => VoiceSearch.debugRecognizer = null);
      expect(await VoiceSearch.recognizeQuery(teams), 'Chelsea');
      expect(seenLocale, 'en-US');
      expect(VoiceSearch.lastStatus, VoiceSearchStatus.ok);
    });

    test('single-string recognizer result still works', () async {
      VoiceSearch.debugRecognizer = (_) async => 'bay in';
      addTearDown(() => VoiceSearch.debugRecognizer = null);
      expect(await VoiceSearch.recognizeQuery(channels), 'bein');
    });

    test('unavailable recognizer reports status, not a crash', () async {
      VoiceSearch.debugRecognizer = (_) async =>
          throw PlatformException(code: 'VOICE_UNAVAILABLE');
      addTearDown(() => VoiceSearch.debugRecognizer = null);
      expect(await VoiceSearch.recognizeQuery(teams), isNull);
      expect(VoiceSearch.lastStatus, VoiceSearchStatus.unavailable);
      expect(
        VoiceSearch.failureMessage(burmese: false),
        contains('Type your search'),
      );
    });
  });

  group('channel search', () {
    final bein = {'name': 'beIN Sports 1', 'category': 'beIN Sports'};

    test('heard beIN spellings match beIN channels', () {
      for (final query in ['be in', 'bay in', 'bn sports', 'bein']) {
        expect(
          channelMatchesProgrammeQuery(bein, const [], query),
          isTrue,
          reason: query,
        );
      }
    });

    test('different channel number does not fuzzy-match', () {
      expect(
          channelMatchesProgrammeQuery(
              {'name': 'Channel 1'}, const [], 'channel200'),
          isFalse);
      expect(
          channelMatchesProgrammeQuery(
              {'name': 'beIN Sports 2'}, const [], 'bein sports 1'),
          isFalse);
    });

    test('substring accident does not fuzzy-match', () {
      expect(
          channelMatchesProgrammeQuery(
              {'name': 'Winter Sports'}, const [], 'inter'),
          isFalse);
    });

    test('unrelated query does not fuzzy-match beIN', () {
      expect(channelMatchesProgrammeQuery(bein, const [], 'banana'), isFalse);
    });
  });
}
