import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../admin_settings.dart';
import '../services/admin_improvements.dart';
import '../services/stream_detector_service.dart';
import 'admin_feedback.dart';
import 'secret_text.dart';

/// Detector copy helpers (A-9), extracted to keep the detector page
/// under the giant-file ratchet.
String detectorLabelFor(DetectedStream item) {
  final host = Uri.tryParse(item.url)?.host ?? '';
  return host.isEmpty
      ? '${item.type.toUpperCase()} line'
      : '$host ${item.type.toUpperCase()}';
}

// A-9: copy with feedback; referer/origin copies confirm first.
Future<void> copyDetectedStream(
    BuildContext context, DetectedStream item, String text,
    {bool includesHeaders = false}) async {
  if (includesHeaders &&
      (item.referer.isNotEmpty || item.origin.isNotEmpty) &&
      !await confirmSecretCopy(context)) {
    return;
  }
  await Clipboard.setData(ClipboardData(text: text));
  if (context.mounted) {
    showAdminMessage(context, 'Copied ${detectorLabelFor(item)}.');
  }
}

/// One-tap Copy text in the format chosen in Admin settings.
String detectorCopyText(DetectedStream item) {
  final preset = switch (AdminSettings.instance.copyFormat.value) {
    'app' => CopyPreset.app,
    'telegram' => CopyPreset.telegram,
    'm3u' => CopyPreset.m3u,
    _ => null,
  };
  if (preset == null) return item.url;
  return formatCopyPreset(
    preset,
    label: detectorLabelFor(item),
    url: item.url,
    referer: item.referer,
    origin: item.origin,
  );
}

