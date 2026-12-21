import 'dart:js_interop';

import 'error_logging.dart';

/// Web speech recognition bridge. The implementation lives in
/// user_app/web/shell.js (window.ncaVoiceSearch) so feature detection,
/// secure-context and mic-permission errors stay in one JS place;
/// Dart only receives a JSON string:
///   {"alternatives":["Chelsea","chao sea"]}
///   {"error":"unsupported"|"insecure"|"not-allowed"|"no-speech"|...}
/// A null return means the shell script has not run yet.
@JS('ncaVoiceSearch')
external JSPromise<JSString?> _ncaVoiceSearch(JSString localeTag);

@JS('ncaVoiceSearchSupported')
external JSBoolean? _ncaVoiceSearchSupported();

Future<String?> recognizeSpeechWeb(String localeTag) async {
  try {
    final result = await _ncaVoiceSearch(localeTag.toJS).toDart;
    return result?.toDart;
  } catch (error, stack) {
    logCaughtError('voice_recognizer_bridge_web', error, stack);
    return null;
  }
}

bool get voiceSearchWebSupported {
  try {
    return _ncaVoiceSearchSupported()?.toDart ?? false;
  } catch (error, stack) {
    logCaughtError('voice_recognizer_bridge_web.supported', error, stack);
    return false;
  }
}
