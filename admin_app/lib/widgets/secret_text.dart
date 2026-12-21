import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// A-25: secret material is masked by default; reveal is an explicit tap
/// and auto-re-hides after 15 seconds.
class SecretText extends StatefulWidget {
  const SecretText({super.key, required this.label, required this.value});
  final String label;
  final String value;
  @override
  State<SecretText> createState() => _SecretTextState();
}

class _SecretTextState extends State<SecretText> {
  bool _visible = false;
  Timer? _timer;
  @override
  void didUpdateWidget(SecretText old) {
    super.didUpdateWidget(old);
    if (old.value != widget.value) { _visible = false; _timer?.cancel(); }
  }
  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: SelectableText(
              _visible
                  ? '${widget.label}: ${widget.value}'
                  : '${widget.label}: saved (hidden)',
              style: const TextStyle(fontSize: 12),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: _visible ? 'Hide ${widget.label}' : 'Show ${widget.label}',
            icon: Icon(_visible ? Icons.visibility_off : Icons.visibility,
                size: 18),
            onPressed: () {
              setState(() => _visible = !_visible);
              _timer?.cancel();
              if (_visible) {
                _timer = Timer(const Duration(seconds: 15), () {
                  if (mounted) setState(() => _visible = false);
                });
              }
            },
          ),
        ],
      );
}

/// Confirm before copying/sharing text that contains keys (A-26).
Future<bool> confirmSecretCopy(BuildContext context) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Contains stream keys'),
        content: const Text(
            'This includes ClearKey/stream credentials. Anyone with it can use the line. Continue only for a trusted recipient.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Continue')),
        ],
      ),
    ) ==
    true;

/// A3-15: one copy path; secret fields always confirm first.
bool lineHasSecret(Map line) => const ['key_id','key_data','referer','origin','license_url','user_agent']
    .any((k) => '${line[k] ?? ''}'.isNotEmpty);
Future<bool> copyLineField(BuildContext context, String value,
    {bool secret = false}) async {
  if (secret && !await confirmSecretCopy(context)) return false;
  await Clipboard.setData(ClipboardData(text: value));
  return true;
}
String maskedUrlLabel(Object? raw) {
  final uri = Uri.tryParse('${raw ?? ''}');
  if (uri == null || uri.host.isEmpty) return 'URL saved (hidden)';
  final path = uri.pathSegments.isEmpty ? '' : '/${uri.pathSegments.first}/…';
  return '${uri.host}$path';
}
