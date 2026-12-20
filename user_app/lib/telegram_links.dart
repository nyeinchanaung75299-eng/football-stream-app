/// T35: single home for Telegram identities. A bot rename/handle change
/// is a one-file change (or a build-time --dart-define override for
/// customer builds); no server config endpoint exists yet, so there is
/// deliberately no extra network fetch on the loading path.
const telegramViewerBot = String.fromEnvironment(
  'TELEGRAM_VIEWER_BOT',
  defaultValue: 'NCAFootballViewer_bot',
);
const telegramContactHandle = String.fromEnvironment(
  'TELEGRAM_CONTACT_HANDLE',
  defaultValue: 'NyeinCHANAUNG7',
);

final _usernamePattern = RegExp(r'^[A-Za-z][A-Za-z0-9_]{4,31}$');
final _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

/// Report deep link, or null when the bot name or channel id is not in
/// the expected shape (the bot re-validates server-side regardless).
Uri? telegramReportUri(String channelId) {
  if (!_usernamePattern.hasMatch(telegramViewerBot) ||
      !_uuidPattern.hasMatch(channelId.trim())) {
    return null;
  }
  return Uri.https(
      't.me', '/$telegramViewerBot', {'start': 'report_${channelId.trim()}'});
}

Uri? telegramContactUri() => _usernamePattern.hasMatch(telegramContactHandle)
    ? Uri.https('t.me', '/$telegramContactHandle')
    : null;
