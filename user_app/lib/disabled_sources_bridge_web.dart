import 'dart:convert';
import 'dart:js_interop';

import 'package:flutter/foundation.dart';

import 'error_logging.dart';

/// V-36: status.json disabled_sources kill switch, consumed on web.
/// shell.js fetches status.json once and notifies through this bridge.
final ValueNotifier<Set<String>> disabledSources =
    ValueNotifier<Set<String>>(const <String>{});

@JS('ncaDisabledSourcesJson')
external JSString? _disabledJson();

@JS('ncaOnDisabledSources')
external void _onDisabled(JSFunction callback);

bool _initialized = false;

Set<String> _parse(String? raw) {
  try {
    final decoded = jsonDecode(raw ?? '[]');
    if (decoded is! List) return const <String>{};
    return decoded
        .whereType<String>()
        .map((value) => switch (value.trim().toLowerCase()) {
              'live2' => 'repository',
              'hl' => 'highlights',
              final other => other,
            })
        .where((value) => value.isNotEmpty)
        .take(32)
        .toSet();
  } catch (error, stack) {
    logCaughtError('disabled_sources_parse', error, stack);
    return const <String>{};
  }
}

void initDisabledSources() {
  if (_initialized) return;
  _initialized = true;
  try {
    disabledSources.value = _parse(_disabledJson()?.toDart);
    _onDisabled(((JSString raw) {
      disabledSources.value = _parse(raw.toDart);
    }).toJS);
  } catch (error, stack) {
    logCaughtError('disabled_sources_bridge_web', error, stack);
  }
}
