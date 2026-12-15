import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../viewer_notifications.dart';

class ViewerNotificationSettings extends StatefulWidget {
  const ViewerNotificationSettings({super.key});

  @override
  State<ViewerNotificationSettings> createState() =>
      _ViewerNotificationSettingsState();
}

class _ViewerNotificationSettingsState
    extends State<ViewerNotificationSettings> {
  final _service = ViewerNotifications.instance;
  bool _saving = false;
  String? _error;

  Future<void> _toggle(bool enabled) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await _service.setEnabled(enabled);
    } catch (error) {
      if (mounted)
        setState(
          () => _error = error is StateError
              ? error.message.toString()
              : 'Could not update notifications. Try again.',
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Notifications')),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SwitchListTile(
          value: _service.enabled,
          title: const Text('Viewer announcements'),
          subtitle: Text(
            _service.configured
                ? 'Live match announcements and NCA updates'
                : 'Push notifications are unavailable on this device.',
          ),
          onChanged: _saving || !_service.configured ? null : _toggle,
        ),
        if (_error case final message?) Text(message),
        if (_service.enabled && _service.installationId != null)
          ListTile(
            leading: const Icon(Icons.copy),
            title: const Text('Copy test device code'),
            onTap: () async {
              await Clipboard.setData(
                ClipboardData(text: _service.installationId!),
              );
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Test device code copied.')),
                );
              }
            },
          ),
      ],
    ),
  );
}
