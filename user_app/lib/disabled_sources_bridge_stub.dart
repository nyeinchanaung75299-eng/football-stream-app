import 'package:flutter/foundation.dart';

/// Non-web: no status.json kill switch; nothing is disabled.
final ValueNotifier<Set<String>> disabledSources =
    ValueNotifier<Set<String>>(const <String>{});

void initDisabledSources() {}
