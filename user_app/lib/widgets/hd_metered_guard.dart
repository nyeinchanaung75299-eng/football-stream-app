import 'package:flutter/material.dart';

import '../viewer_connectivity.dart';
import '../viewer_helpers.dart';
import '../viewer_language.dart';
import '../viewer_preferences.dart';

/// Checklist 60, shared by every tab: warn before an HD line starts on
/// metered (mobile) data when the setting is on. Returns true to play.
/// Previously only the Live tab warned; Channels/Live2/Highlights did not.
Future<bool> confirmHdOnMetered(
  BuildContext context, {
  required Object? resolution,
}) async {
  final prefs = ViewerPreferences.instance;
  await prefs.load();
  if (!shouldWarnHdOnMetered(
    warnEnabled: prefs.meteredWarning,
    metered: viewerConnectivityCached().metered,
    resolution: resolution,
  )) {
    return true;
  }
  if (!context.mounted) return false;
  final proceed = await showDialog<bool>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(viewerText(dialog, 'Mobile data', 'Mobile data')),
      content: Text(viewerText(
        dialog,
        'This HD line may use a lot of mobile data. Continue?',
        'ဒီ HD line က mobile data အများကြီး ကုန်နိုင်သည်။ ဆက်ဖွင့်မလား။',
      )),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog, false),
          child: Text(viewerText(dialog, 'Cancel', 'မဖွင့်တော့ပါ')),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, true),
          child: Text(viewerText(dialog, 'Watch', 'ကြည့်မယ်')),
        ),
      ],
    ),
  );
  return proceed == true;
}
