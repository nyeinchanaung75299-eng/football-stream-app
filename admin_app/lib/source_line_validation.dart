Map<String, String?> sourceLineKeyFields(Map<String, dynamic> line) {
  // Existing providers may omit keys entirely. An update must then preserve
  // the administrator's current pair rather than replace it with nulls.
  if (!line.containsKey('key_id') && !line.containsKey('key_data')) return {};
  String? normalized(dynamic value) {
    final text = value?.toString().trim().replaceAll('-', '') ?? '';
    return RegExp(r'^[0-9a-fA-F]{32}$').hasMatch(text)
        ? text.toLowerCase()
        : null;
  }

  if (line['stream_type']?.toString().toLowerCase() == 'dash') {
    final id = normalized(line['key_id']);
    final data = normalized(line['key_data']);
    if (id != null && data != null) {
      return {'key_id': id, 'key_data': data};
    }
  }
  if (line.containsKey('key_id') &&
      line.containsKey('key_data') &&
      (line['key_id']?.toString().trim().isEmpty ?? true) &&
      (line['key_data']?.toString().trim().isEmpty ?? true)) {
    return {'key_id': null, 'key_data': null};
  }
  return {};
}

String? manualClearKeyError({
  required String streamType,
  required String keyId,
  required String keyData,
}) {
  final id = keyId.trim();
  final data = keyData.trim();
  final hasKey = id.isNotEmpty || data.isNotEmpty;
  if (!hasKey) return null;
  if (streamType.toLowerCase() != 'dash') {
    return 'ClearKey can only be used with a DASH / MPD stream.';
  }
  final fields = sourceLineKeyFields({
    'stream_type': streamType,
    'key_id': id,
    'key_data': data,
  });
  if (fields['key_id'] == null) {
    return 'Enter both ClearKey values as 32 hexadecimal characters. '
        'Hyphens in Key ID are allowed.';
  }
  return null;
}
