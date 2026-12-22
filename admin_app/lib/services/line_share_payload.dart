/// Export only the fields already available in the Admin copy menu. Never
/// serialize entire API rows (which may include unrelated account metadata).
class LineSharePayload {
  LineSharePayload(this.matchName, Iterable<Map> rows)
      : lines = rows
            .map((row) => Map<String, String>.fromEntries([
                  for (final key in const [
                    'label',
                    'stream_type',
                    'stream_url',
                    'referer',
                    'origin',
                    'key_id',
                    'key_data'
                  ])
                    if (row[key]?.toString().trim().isNotEmpty == true)
                      MapEntry(key, row[key].toString().trim()),
                ]))
            .toList();

  LineSharePayload._(this.matchName, this.lines);

  final String matchName;
  final List<Map<String, String>> lines;

  bool get hasKeys =>
      lines.any((l) => l.containsKey('key_id') || l.containsKey('key_data'));
  bool get hasHeaders =>
      lines.any((l) => l.containsKey('referer') || l.containsKey('origin'));

  /// Copy with key/header fields optionally excluded (A-84).
  LineSharePayload filtered({bool includeKeys = true, bool includeHeaders = true}) =>
      LineSharePayload._(matchName, [
        for (final line in lines)
          {
            for (final e in line.entries)
              if ((includeKeys || (e.key != 'key_id' && e.key != 'key_data')) &&
                  (includeHeaders || (e.key != 'referer' && e.key != 'origin')))
                e.key: e.value,
          },
      ]);

  static String details(Map line) => [
        'URL: ${line['stream_url'] ?? ''}',
        for (final pair in const {
          'referer': 'Referer',
          'origin': 'Origin',
          'key_id': 'Key ID',
          'key_data': 'Key Data'
        }.entries)
          if (line[pair.key]?.toString().isNotEmpty == true)
            '${pair.value}: ${line[pair.key]}',
      ].join('\n');

  // A2-25: one secret definition — keys AND headers.
  bool get hasSecrets => containsSecrets;

  // T3-6: masked preview hides URL host/path and headers too, not
  // only DRM keys.
  static String _maskUrl(String? value) {
    final uri = Uri.tryParse(value ?? '');
    if (uri == null || uri.host.isEmpty) return 'saved (hidden)';
    return '${uri.scheme}://${uri.host}/… (hidden)';
  }

  String _render(
          {required bool includeKeys,
          bool includeHeaders = true,
          bool maskSecrets = false}) =>
      [
        matchName,
        for (var i = 0; i < lines.length; i++) ...[
          '',
          '${i + 1}. ${lines[i]['label'] ?? 'Line'}',
          if (lines[i]['stream_type'] != null)
            'Type: ${lines[i]['stream_type']!.toUpperCase()}',
          details({
            ...lines[i],
            if (!includeKeys) 'key_id': '',
            if (!includeKeys) 'key_data': '',
            if (!includeHeaders) 'referer': '',
            if (!includeHeaders) 'origin': '',
            if (maskSecrets) 'stream_url': _maskUrl(lines[i]['stream_url']),
            if (maskSecrets && (lines[i]['referer']?.isNotEmpty ?? false))
              'referer': 'saved (hidden)',
            if (maskSecrets && (lines[i]['origin']?.isNotEmpty ?? false))
              'origin': 'saved (hidden)',
            if (maskSecrets && (lines[i]['key_id']?.isNotEmpty ?? false))
              'key_id': 'saved (hidden)',
            if (maskSecrets && (lines[i]['key_data']?.isNotEmpty ?? false))
              'key_data': 'saved (hidden)',
          }),
        ],
      ].join('\n');

  /// T3-6: "without keys" also excludes Referer/Origin headers.
  String get textWithoutKeys =>
      _render(includeKeys: false, includeHeaders: false);
  String get maskedText =>
      _render(includeKeys: true, maskSecrets: true);

  String get text => _render(includeKeys: true);

  /// T1: true when any line carries keys/referer/origin. Such payloads
  /// must never travel in a t.me URL (browser history, proxy/server logs,
  /// link copies); they are shared as a .txt file only, after a warning.
  bool get containsSecrets => lines.any((line) => const [
        'key_id',
        'key_data',
        'referer',
        'origin'
      ].any((key) => (line[key] ?? '').isNotEmpty));

  // Avoid oversized browser/deep-link URLs. Large exports use a text file
  // through the system share sheet instead of silently truncating any line.
  Uri? get telegramUri {
    if (containsSecrets) return null;
    final first =
        lines.isEmpty ? null : Uri.tryParse(lines.first['stream_url'] ?? '');
    if (first == null ||
        !const {'https', 'http'}.contains(first.scheme) ||
        first.host.isEmpty ||
        first.userInfo.isNotEmpty) return null;
    // A-26: keys never go in a t.me URL (history/logs/referrer). Share
    // them separately via the confirmed copy/export step if needed.
    final safe = textWithoutKeys;
    final body =
        safe.replaceFirst('URL: $first\n', '').replaceFirst('URL: $first', '');
    final uri = Uri.https(
        't.me', '/share/url', {'url': first.toString(), 'text': body});
    return uri.toString().length <= 7000 && safe.length <= 3500 ? uri : null;
  }

  String get filename {
    final name = matchName
        .replaceAll(RegExp(r'[^a-zA-Z0-9_-]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return '${name.isEmpty ? 'match' : name.substring(0, name.length.clamp(0, 80))}-lines.txt';
  }
}
