import '../widgets/admin_feedback.dart';
import 'package:flutter/material.dart';

import '../services/error_logging.dart';

import '../services/function_gateway.dart';
import 'package:url_launcher/url_launcher.dart';

/// Registers both Telegram webhooks from already configured Supabase secrets.
/// No BotFather token or Telegram secret ever reaches the Admin browser.
class TelegramSetupPage extends StatefulWidget {
  const TelegramSetupPage({super.key});

  @override
  State<TelegramSetupPage> createState() => _TelegramSetupPageState();
}

class _TelegramSetupPageState extends State<TelegramSetupPage> {
  bool connecting = false;
  bool checkingStatus = false;
  String? result;
  bool connected = false;

  @override
  void initState() {
    super.initState();
    // A2-17: show the current webhook state on open (read-only status
    // check, no re-registration) instead of a blank page that invites
    // an overwrite Connect tap.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) checkStatus();
    });
  }

  Future<void> openBot(String url) async {
    final ok = await launchUrl(Uri.parse(url),
        mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      setState(() => result = 'Could not open Telegram. '
          'Open the bot manually: $url');
    }
  }

  // T-22: status-only check, no webhook re-registration.
  Future<void> checkStatus() async {
    if (checkingStatus || connecting) return;
    setState(() { checkingStatus = true; result = null; });
    try {
      final data = await FunctionGateway.invoke('telegram-connect',
          body: const {'action': 'status'});
      if (data is! Map<String, dynamic>) {
        throw const FormatException('Unexpected status');
      }
      final bots = data['bots'];
      final lines = bots is List
          ? bots.whereType<Map>().map((b) =>
              '${b['connected'] == true ? '✅' : '⚠️'} ${b['bot']}: '
              'webhook ${b['webhook_url_ok'] == true ? 'OK' : 'MISMATCH'}, '
              'pending ${b['pending_update_count'] ?? 0}'
              '${b['last_error'] != null ? ', last_error present' : ''}').join('\n')
          : 'No status returned.';
      if (mounted) {
        setState(() { connected = data['connected'] == true; result = lines; });
      }
    } catch (error, stack) {
      logCaughtError('telegram setup status', error, stack);
      if (mounted) {
        setState(() => result =
            'Could not check status. Check the network and try again.');
      }
    } finally {
      if (mounted) setState(() => checkingStatus = false);
    }
  }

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
      // T3-17/T3-44: show per-bot stage/error, not a generic failure.
      final bots = data['bots'];
      final perBot = bots is List
          ? bots.whereType<Map>().map((b) {
              final name = b['bot']?.toString() ?? 'Bot';
              if (b['connected'] == true) return '✅ $name connected';
              final stage = b['stage']?.toString();
              final lastError = b['last_error']?.toString();
              return '⚠️ $name not connected'
                  '${stage != null && stage != 'done' ? ' (failed at $stage)' : ''}'
                  '${lastError != null ? ' — webhook last_error present' : ''}'
                  '${b['admin_allowlist_configured'] == false ? ' — TG_ADMIN_USER_IDS missing/non-numeric' : ''}';
            }).join('\n')
          : '';
      if (!mounted) return;
      setState(() {
        connected = ok;
        result = ok
            ? 'Viewer and Private Admin webhooks are connected. '
                'Send /start to Viewer, then /whoami to Private Admin.'
            : [
                data['error']?.toString() ??
                    'Could not connect both Telegram bots. Check the '
                        'five Supabase secrets (incl. TG_ADMIN_USER_IDS).',
                if (perBot.isNotEmpty) perBot,
              ].join('\n');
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
              'After saving the five private Edge Function secrets in '
              'Supabase (TG_VIEWER_BOT_TOKEN, TG_VIEWER_WEBHOOK_SECRET, '
              'TG_ADMIN_BOT_TOKEN, TG_ADMIN_WEBHOOK_SECRET, '
              'TG_ADMIN_USER_IDS), connect the webhooks here. Bot tokens '
              'and secrets stay in Supabase. Admin commands are scoped '
              'to allowlisted chats only.',
            ),
            const SizedBox(height: 12),
            const Text(
              'Current webhook state loads automatically when this page '
              'opens (read-only check, nothing is changed). Connect '
              're-registers (overwrites) both webhooks, so only connect '
              'when you mean to replace the current registration.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: checkingStatus ? null : checkStatus,
              icon: const Icon(Icons.fact_check_outlined),
              label: Text(checkingStatus ? 'Checking…' : 'Check current status'),
            ),
            const SizedBox(height: 12),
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
              SelectableText(result!,
                  style: TextStyle(
                      color: connected
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 24),
            Row(children: [
              Expanded(child: OutlinedButton.icon(
                onPressed: () => openBot('https://t.me/NCAFootballViewer_bot'),
                icon: const Icon(Icons.open_in_new),
                label: const Text('Open Viewer bot'),
              )),
              const SizedBox(width: 8),
              Expanded(child: OutlinedButton.icon(
                onPressed: () => openBot('https://t.me/NCAPrivate_bot'),
                icon: const Icon(Icons.open_in_new),
                label: const Text('Open Admin bot'),
              )),
            ]),
            const SizedBox(height: 18),
            const Text('After connecting:'),
            const SizedBox(height: 8),
            const Text('1. Open @NCAFootballViewer_bot and send /start.\n'
                '2. Open @NCAPrivate_bot and send /whoami.\n'
                '3. Add your numeric Telegram User ID to the private '
                'Supabase secret TG_ADMIN_USER_IDS.\n'
                '4. Tap Connect Telegram bots again (command scope is '
                'per allowlisted chat).\n'
                '5. In Private Admin Bot, send /health or /bein.\n'
                'Note: Admin command menu covers the first 20 '
                'allowlisted IDs.'),
            const SizedBox(height: 18),
            const Text(
              'Automatic push is live: Viewer match reminders and '
              'Private Admin live/readiness/probe alerts run from the '
              'scheduler pulses. Commands: /menu in each bot lists them.\n'
              'Secret rotation: after rotating a webhook secret, delete '
              'the *_WEBHOOK_SECRET_PREV secret once verified (~15 min). '
              'If a bot is renamed in BotFather, set '
              'TG_VIEWER_BOT_USERNAME / TG_ADMIN_BOT_USERNAME in Supabase '
              'secrets to the new name, then rerun Connect.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        )),
      );
}
