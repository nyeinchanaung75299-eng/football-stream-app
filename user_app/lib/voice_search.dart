import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'error_logging.dart';
import 'search_fuzzy.dart';
import 'voice_recognizer_bridge.dart';

/// Why a voice search produced no query, so callers can say something
/// more useful than "not available" and leave text search as fallback.
enum VoiceSearchStatus {
  ok,
  unsupported,
  insecureContext,
  permissionDenied,
  noSpeech,
  unavailable,
}

/// Voice search via the platform speech recognizer.
///
/// Android uses RecognizerIntent (system speech UI) from MainActivity:
/// no plugin, no RECORD_AUDIO permission in our manifest (the system
/// recognizer app owns the mic permission).
///
/// Team and channel names are English, so recognition always runs in
/// en-US even when the UI is Burmese: a my-MM recognizer transcribes
/// "Chelsea" into Burmese script that exact search cannot match, while
/// en-US at least returns a near miss that [bestVoiceQuery] can map
/// back to the real name. The recognizer is asked for several
/// alternatives, not just its top guess, because the correct name is
/// often the second or third hypothesis.
///
/// Web (including iOS Safari / installed PWA where the browser
/// exposes it) uses webkitSpeechRecognition through shell.js with the
/// same alternatives + fuzzy resolution. Where the browser has no
/// recognizer, is not a secure context, or mic permission is denied,
/// recognition reports that status and text search stays the fallback
/// instead of a dead mic button pretending to listen.
class VoiceSearch {
  static const MethodChannel _channel = MethodChannel(
    'football_stream/voice_search',
  );

  /// Locale team/channel names are recognized in. See class doc.
  static const recognitionLocale = 'en-US';

  /// Test seam: replace the channel handler result. May return a
  /// single transcript or a list of alternatives, like the platform.
  @visibleForTesting
  static Future<Object?> Function(String localeTag)? debugRecognizer;

  /// Status of the most recent recognition attempt.
  static VoiceSearchStatus lastStatus = VoiceSearchStatus.unavailable;

  /// Whether this platform/browser can recognize speech at all.
  /// Android: assumed yes (the intent resolves or errors at tap time).
  /// Web: real feature detection in shell.js.
  static bool get supported => !kIsWeb || voiceSearchWebSupported;

  /// All cleaned recognition alternatives, best first. Empty when
  /// recognition is unavailable / cancelled / produced nothing usable;
  /// [lastStatus] says why.
  static Future<List<String>>? _inFlight;

  static Future<List<String>> recognizeAlternatives() {
    // V2-34: single-flight; concurrent taps share one recognition.
    return _inFlight ??= _recognizeAlternatives().whenComplete(() {
      _inFlight = null;
    });
  }

  static Future<List<String>> _recognizeAlternatives() async {
    lastStatus = VoiceSearchStatus.unavailable;
    try {
      Object? raw;
      final future = () async {
        if (debugRecognizer != null) {
          return debugRecognizer!(recognitionLocale);
        } else if (kIsWeb) {
          return _parseWebResult(await recognizeSpeechWeb(recognitionLocale));
        } else {
          return _channel.invokeMethod<Object?>('recognize', {
            'locale': recognitionLocale,
          });
        }
      }();
      raw = await future.timeout(const Duration(seconds: 30));
      final values = switch (raw) {
        String text => [text],
        List list => list.map((e) => e?.toString()),
        _ => const <String?>[],
      };
      final cleaned = <String>[];
      for (final value in values) {
        final text = cleanTranscript(value);
        if (text != null && !cleaned.contains(text)) cleaned.add(text);
      }
      if (cleaned.isNotEmpty) {
        lastStatus = VoiceSearchStatus.ok;
      } else if (lastStatus == VoiceSearchStatus.unavailable) {
        lastStatus = VoiceSearchStatus.noSpeech;
      }
      return cleaned;
    } on TimeoutException {
      lastStatus = VoiceSearchStatus.noSpeech;
      return const [];
    } on PlatformException {
      lastStatus = VoiceSearchStatus.unavailable;
      return const [];
    } on MissingPluginException {
      lastStatus = VoiceSearchStatus.unsupported;
      return const [];
    }
  }

  /// Parses the shell.js JSON contract (see
  /// voice_recognizer_bridge_web.dart) into alternatives, recording
  /// the failure status for the caller message.
  static List<String> _parseWebResult(String? json) {
    if (json == null || json.isEmpty) {
      lastStatus = VoiceSearchStatus.unsupported;
      return const [];
    }
    try {
      final decoded = jsonDecode(json);
      if (decoded is Map) {
        final alternatives = decoded['alternatives'];
        if (alternatives is List) {
          return alternatives.map((e) => e.toString()).toList();
        }
        lastStatus = switch (decoded['error']) {
          'unsupported' => VoiceSearchStatus.unsupported,
          'insecure' => VoiceSearchStatus.insecureContext,
          'not-allowed' ||
          'service-not-allowed' => VoiceSearchStatus.permissionDenied,
          'no-speech' || 'aborted' => VoiceSearchStatus.noSpeech,
          _ => VoiceSearchStatus.unavailable,
        };
      }
    } catch (error, stack) {
      logCaughtError('voice_search.web_result', error, stack);
      lastStatus = VoiceSearchStatus.unavailable;
    }
    return const [];
  }

  /// Recognizes speech and resolves it against [candidates] (loaded
  /// team/league/channel names) into the query search should run:
  /// alias-expanded ("bay in" -> "bein") or the nearest real name
  /// ("chao sea" -> "Chelsea"). Null when nothing was heard.
  static Future<String?> recognizeQuery(Iterable<String> candidates) async {
    final alternatives = await recognizeAlternatives();
    if (alternatives.isEmpty) return null;
    return bestVoiceQuery(alternatives, candidates);
  }

  /// Single best transcript, or null. Kept for callers with no
  /// candidate list to resolve against.
  static Future<String?> recognize() async {
    final alternatives = await recognizeAlternatives();
    return alternatives.isEmpty ? null : alternatives.first;
  }

  /// User-facing reason for the last failed attempt. Text search is
  /// always still there, so every message points back to typing.
  static String failureMessage({required bool burmese}) {
    final (en, my) = switch (lastStatus) {
      VoiceSearchStatus.permissionDenied => (
        'Microphone permission is off. Allow it in browser settings, or type your search.',
        'Microphone ခွင့်ပြုချက် ပိတ်ထားတယ်။ Browser settings မှာ ဖွင့်ပါ၊ ဒါမှမဟုတ် စာရိုက်ရှာပါ။',
      ),
      VoiceSearchStatus.insecureContext => (
        'Voice search needs a secure (HTTPS) page. Type your search instead.',
        'Voice search က HTTPS page မှာပဲ ရတယ်။ စာရိုက်ရှာပါ။',
      ),
      VoiceSearchStatus.unsupported => (
        'Voice search is not supported in this browser. Type your search instead.',
        'ဒီ browser မှာ voice search မရဘူး။ စာရိုက်ရှာပါ။',
      ),
      VoiceSearchStatus.noSpeech => (
        'Did not catch that. Try again, or type your search.',
        'အသံ မဖမ်းမိဘူး။ ထပ်ပြောကြည့်ပါ၊ ဒါမှမဟုတ် စာရိုက်ရှာပါ။',
      ),
      _ => (
        'Voice search is not available on this device. Type your search instead.',
        'ဒီဖုန်းတွင် အသံဖြင့် ရှာမရပါ။ စာရိုက်ရှာပါ။',
      ),
    };
    return burmese ? my : en;
  }

  /// Recognizers append sentence punctuation ("Arsenal.") and stray
  /// whitespace; search needles must not carry either.
  static String? cleanTranscript(String? raw) {
    if (raw == null) return null;
    var text = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
    text = text.replaceAll(RegExp(r'[.!?။]+$'), '').trim();
    if (text.isEmpty || text.length > 80) return null;
    return text;
  }
}
