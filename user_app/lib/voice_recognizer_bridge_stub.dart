/// Non-web: no JS speech recognizer. Android uses the platform
/// channel in voice_search.dart instead.
Future<String?> recognizeSpeechWeb(String localeTag) async => null;

/// Non-web builds never claim web voice support.
bool get voiceSearchWebSupported => false;
