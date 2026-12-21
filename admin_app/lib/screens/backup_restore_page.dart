import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../network_endpoints.dart';
import '../services/admin_improvements.dart';
import '../widgets/admin_feedback.dart';
import '../widgets/secret_text.dart';

/// #94 Backup/restore export. Export copies JSON to the clipboard;
/// stream URLs/keys are excluded unless the admin explicitly opts in
/// (after the secret-copy confirmation). Restore creates drafts/hidden
/// rows only — nothing goes live without a later manual publish.
class BackupRestorePage extends StatefulWidget {
  const BackupRestorePage({super.key});

  @override
  State<BackupRestorePage> createState() => _BackupRestorePageState();
}

class _BackupRestorePageState extends State<BackupRestorePage> {
  bool _busy = false;
  String? _status;
  final _importText = TextEditingController();

  @override
  void dispose() {
    _importText.dispose();
    super.dispose();
  }

  Future<void> _export({required bool includeSecrets}) async {
    if (_busy) return;
    if (includeSecrets && !await confirmSecretCopy(context)) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final db = Supabase.instance.client;
      final channels = await db
          .from('channels')
          .select('id,name,category,image_url,sort_order,is_active')
          .order('sort_order')
          .limit(500)
          .timeout(const Duration(seconds: 15));
      final matches = await db
          .from('matches')
          .select(
            'id,league,home_team,away_team,home_logo_url,away_logo_url,kickoff_at,sort_order,is_featured',
          )
          .isFilter('deleted_at', null)
          .order('kickoff_at', ascending: false)
          .limit(500)
          .timeout(const Duration(seconds: 15));
      final json = buildBackupJson(
        channels: List<Map<String, dynamic>>.from(channels),
        matches: List<Map<String, dynamic>>.from(matches),
        exportedAt: DateTime.now(),
        includeSecrets: includeSecrets,
      );
      await Clipboard.setData(ClipboardData(text: json));
      if (mounted) {
        setState(
          () => _status =
              'Backup copied: ${channels.length} channels, ${matches.length} matches'
              '${includeSecrets ? ' (with stream secrets — keep private)' : ' (no stream URLs/keys)'}.',
        );
      }
    } catch (error) {
      if (mounted) showAdminError(context, 'Backup export failed.', error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    if (_busy) return;
    final parsed = parseBackupJson(_importText.text);
    if (parsed == null) {
      setState(
        () => _status =
            'That text is not an NCA Admin backup. Paste the exported JSON.',
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Restore backup as drafts?'),
        content: Text(
          '${parsed.matches.length} match(es) will be added as drafts and '
          '${parsed.channels.length} channel(s) as hidden. Existing data '
          'is not changed or deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Restore as drafts'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    var restoredMatches = 0;
    var restoredChannels = 0;
    try {
      final db = Supabase.instance.client;
      for (final match in parsed.matches.take(200)) {
        await db
            .from('matches')
            .insert({
              'id': const Uuid().v4(),
              'league': match['league'] ?? 'Football',
              'home_team': match['home_team'] ?? 'Home',
              'away_team': match['away_team'] ?? 'Away',
              'home_logo_url': match['home_logo_url'],
              'away_logo_url': match['away_logo_url'],
              'kickoff_at':
                  match['kickoff_at'] ??
                  DateTime.now().toUtc().toIso8601String(),
              'sort_order': match['sort_order'] ?? 0,
              'is_live': false,
              'is_finished': false,
              'is_active': true,
              'is_featured': match['is_featured'] ?? false,
              'publish_state': 'draft',
              'source': 'manual',
              'status_short': 'NS',
            })
            .timeout(const Duration(seconds: 12));
        restoredMatches++;
      }
      for (final channel in parsed.channels.take(200)) {
        // Channels need at least one line for the editor RPC; restored
        // channels stay hidden until lines are added and published.
        await db
            .rpc(
              'save_channel_editor',
              params: {
                'p_channel_id': null,
                'p_request_id': const Uuid().v4(),
                'p_fields': {
                  'name': '${channel['name'] ?? 'Channel'} (restored)',
                  'category': channel['category'] ?? 'General TV',
                  'image_url': channel['image_url'],
                  'sort_order': channel['sort_order'] ?? 0,
                  'is_active': false,
                },
                'p_lines': [
                  {
                    'label': 'Server 1',
                    'stream_url':
                        channel['stream_url'] ??
                        restorePlaceholderStreamUrl,
                    'sort_order': 0,
                  },
                ],
                'p_removed_ids': <String>[],
              },
            )
            .timeout(const Duration(seconds: 15));
        restoredChannels++;
      }
      if (mounted) {
        setState(
          () => _status =
              'Restored $restoredMatches draft match(es) and '
              '$restoredChannels hidden channel(s). Review before publishing.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _status =
              'Restore stopped after $restoredMatches match(es) / '
              '$restoredChannels channel(s). Nothing was published.',
        );
        showAdminError(context, 'Restore failed part-way.', error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Backup / Restore')),
    body: AdminMaxWidth(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Export copies a JSON backup of channels and matches. '
            'Restore adds drafts/hidden rows only.',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : () => _export(includeSecrets: false),
                icon: const Icon(Icons.download_outlined),
                label: const Text('Copy backup (no secrets)'),
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : () => _export(includeSecrets: true),
                icon: const Icon(Icons.lock_outline),
                label: const Text('Copy full backup'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _importText,
            maxLines: 8,
            decoration: const InputDecoration(
              labelText: 'Paste backup JSON to restore',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _busy ? null : _restore,
            icon: _busy
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.restore_outlined),
            label: const Text('Restore as drafts'),
          ),
          if (_status != null) ...[
            const SizedBox(height: 12),
            Semantics(liveRegion: true, child: Text(_status!)),
          ],
        ],
      ),
    ),
  );
}
