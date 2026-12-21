import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Voice search via the platform speech recognizer.
///
/// Android uses RecognizerIntent (system speech UI) from MainActivity:
/// no plugin, no RECORD_AUDIO permission in our manifest (the system
/// recognizer app owns the mic permission), and it works with whatever
/// language packs the device has (my-MM when available, else en-US).
/// iOS/web have no native bridge in this build, so [recognize] returns
/// null and callers show a plain "not available" message instead of a
/// dead mic button pretending to listen.
class VoiceSearch {
  static const MethodChannel _channel = MethodChannel(
    'football_stream/voice_search',
  );

  /// Test seam: replace the channel handler result.
  @visibleForTesting
  static Future<String?> Function(String localeTag)? debugRecognizer;

  /// Returns the cleaned transcript, or null when recognition is
  /// unavailable / cancelled / produced nothing usable.
  static Future<String?> recognize({required bool burmese}) async {
    final localeTag = burmese ? 'my-MM' : 'en-US';
    try {
      final raw = debugRecognizer != null
          ? await debugRecognizer!(localeTag)
          : await _channel.invokeMethod<String>('recognize', {
              'locale': localeTag,
            });
      return cleanTranscript(raw);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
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
