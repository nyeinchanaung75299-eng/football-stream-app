import '../widgets/admin_feedback.dart';
import 'package:flutter/material.dart';

import '../services/error_logging.dart';

import '../services/function_gateway.dart';

/// Registers both Telegram webhooks from already configured Supabase secrets.
/// No BotFather token or Telegram secret ever reaches the Admin browser.
class TelegramSetupPage extends StatefulWidget {
  const TelegramSetupPage({super.key});

  @override
  State<TelegramSetupPage> createState() => _TelegramSetupPageState();
}

class _TelegramSetupPageState extends State<TelegramSetupPage> {
  bool connecting = false;
  String? result;
  bool connected = false;

  Future<void> connect() async {
    if (connecting) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Re-register Telegram webhooks?'),
        content: const Text(
            'This overwrites the current Viewer and Private Admin webhook registrations.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Connect')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // T34: FunctionGateway fetches the session token itself; do not
    // fetch it here as well.
    setState(() {
      connecting = true;
      result = null;
      connected = false;
    });
    try {
      final data = await FunctionGateway.invoke('telegram-connect', body: const {});
      if (data is! Map<String, dynamic>) {
        throw const FormatException('Unexpected connection status');
      }
      final ok = data['connected'] == true;
      if (!mounted) return;
      setState(() {
        connected = ok;
        result = ok
            ? 'Viewer and Private Admin webhooks are connected. '
                'Send /start to Viewer, then /whoami to Private Admin.'
            : (data['error']?.toString() ??
                'Could not connect both Telegram bots. '
                    'Check that all four Supabase secrets were saved.');
      });
    } catch (error, stack) {
      logCaughtError('telegram setup connect', error, stack);
      if (mounted) {
        setState(() => result =
            'Unable to register Telegram webhooks. Check the network and try again.');
      }
    } finally {
      if (mounted) setState(() => connecting = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Telegram Bots')),
        body: AdminMaxWidth(child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text('Connect NCA Telegram Bots',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 14),
            const ListTile(
              leading: Icon(Icons.notifications_active_outlined),
              title: Text('Viewer Bot'),
              subtitle: Text('@NCAFootballViewer_bot'),
            ),
            const ListTile(
              leading: Icon(Icons.admin_panel_settings_outlined),
              title: Text('Private Admin Bot'),
              subtitle: Text('@NCAPrivate_bot'),
            ),
            const SizedBox(height: 12),
            const Text(
              'After saving four private Edge Function secrets in Supabase, '
              'connect the webhooks here. Bot tokens and secrets stay in Supabase.',
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              onPressed: connecting ? null : connect,
              icon: connecting
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.link_rounded),
              label: Text(connecting ? 'Connecting…' : 'Connect Telegram bots'),
            ),
            if (result != null) ...[
              const SizedBox(height: 16),
              Text(result!,
                  style: TextStyle(
                      color: connected
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 24),
            const Text('After connecting:'),
            const SizedBox(height: 8),
            const Text('1. Open @NCAFootballViewer_bot and send /start.\n'
                '2. Open @NCAPrivate_bot and send /whoami.\n'
                '3. Add your numeric Telegram User ID to the private '
                'Supabase secret TG_ADMIN_USER_IDS.\n'
                '4. In Private Admin Bot, send /health or /bein.'),
            const SizedBox(height: 18),
            const Text(
              'Automatic push is live: Viewer match reminders and '
              'Private Admin live/readiness/probe alerts run from the '
              'scheduler pulses. Commands: /menu in each bot lists them.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        )),
      );
}
