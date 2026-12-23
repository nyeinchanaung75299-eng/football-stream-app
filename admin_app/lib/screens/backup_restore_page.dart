import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../network_endpoints.dart';
import '../services/admin_improvements.dart';
import '../widgets/admin_feedback.dart';
import '../widgets/secret_text.dart';

/// Deterministic UUID from a backup row identity (A-4): restoring the
/// same backup twice upserts the same ids instead of duplicating.
String restoreIdFor(String kind, String identity) {
  final bytes = sha256.convert(utf8.encode('nca-restore:$kind:$identity')).bytes;
  String hex(int start, int end) => bytes
      .sublist(start, end)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  final variant = (bytes[8] & 0x3f) | 0x80;
  return '${hex(0, 4)}-${hex(4, 6)}-4${hex(6, 8).substring(1)}-'
      '${variant.toRadixString(16).padLeft(2, '0')}${hex(9, 10)}-${hex(10, 16)}';
}

/// Backup/restore export. A "full" backup really contains the stream
/// lines (channel_lines + stream_links with URLs/headers/keys, A-2);
/// the no-secrets backup is metadata only and says so. Restore creates
/// drafts/hidden rows only — nothing goes live without manual publish.
class BackupRestorePage extends StatefulWidget {
  const BackupRestorePage({super.key});

  @override
  State<BackupRestorePage> createState() => _BackupRestorePageState();
}

class _BackupRestorePageState extends State<BackupRestorePage> {
  bool _busy = false;
  bool _cancelRequested = false;
  String? _status;
  String? _progress;
  Timer? _clipboardClear;
  final _importText = TextEditingController();

  @override
  void dispose() {
    _clipboardClear?.cancel();
    _importText.dispose();
    super.dispose();
  }

  /// A-3: page through every row instead of a silent 500 cap.
  Future<List<Map<String, dynamic>>> _fetchAll(
    String table,
    String columns,
    String orderColumn,
  ) async {
    final db = Supabase.instance.client;
    final rows = <Map<String, dynamic>>[];
    for (var offset = 0;; offset += 500) {
      var query = db.from(table).select(columns);
      if (table == 'matches') query = query.isFilter('deleted_at', null);
      final page = await query
          .order(orderColumn)
          .range(offset, offset + 499)
          .timeout(const Duration(seconds: 20));
      rows.addAll(List<Map<String, dynamic>>.from(page));
      if (page.length < 500) break;
    }
    return rows;
  }

  Future<void> _export({required bool includeSecrets}) async {
    if (_busy) return;
    if (includeSecrets && !await confirmSecretCopy(context)) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final channels = await _fetchAll(
        'channels',
        'id,name,category,image_url,sort_order,is_active',
        'sort_order',
      );
      final matches = await _fetchAll(
        'matches',
        'id,league,home_team,away_team,home_logo_url,away_logo_url,'
            'kickoff_at,sort_order,is_featured',
        'kickoff_at',
      );
      // Stream secrets are fetched only for the full backup (A-2).
      final channelLines = includeSecrets
          ? await _fetchAll(
              'channel_lines',
              'id,channel_id,label,stream_url,stream_type,referer,origin,'
                  'key_id,key_data,sort_order',
              'sort_order',
            )
          : const <Map<String, dynamic>>[];
      final streamLinks = includeSecrets
          ? await _fetchAll(
              'stream_links',
              'id,match_id,label,stream_url,stream_type,referer,origin,'
                  'key_id,key_data,sort_order',
              'sort_order',
            )
          : const <Map<String, dynamic>>[];
      final json = buildBackupJson(
        channels: channels,
        matches: matches,
        channelLines: channelLines,
        streamLinks: streamLinks,
        exportedAt: DateTime.now(),
        includeSecrets: includeSecrets,
      );
      await Clipboard.setData(ClipboardData(text: json));
      if (includeSecrets) {
        // Do not leave stream secrets sitting in the clipboard (A-2).
        _clipboardClear?.cancel();
        _clipboardClear = Timer(const Duration(seconds: 60), () async {
          final current = await Clipboard.getData(Clipboard.kTextPlain);
          if (current?.text == json) {
            await Clipboard.setData(const ClipboardData(text: ''));
          }
        });
      }
      if (mounted) {
        setState(
          () => _status =
              'Backup copied: ${channels.length} channels, '
              '${matches.length} matches'
              '${includeSecrets ? ', ${channelLines.length} channel lines, ${streamLinks.length} match lines (with stream secrets — keep private; clipboard clears in 60s)' : ' (metadata only, no stream URLs/keys)'}.',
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
            'That text is not a valid NCA Admin backup. Paste the exported JSON.',
      );
      return;
    }
    const cap = 2000;
    final matchCount =
        parsed.matches.length > cap ? cap : parsed.matches.length;
    final channelCount =
        parsed.channels.length > cap ? cap : parsed.channels.length;
    final skipped = (parsed.matches.length - matchCount) +
        (parsed.channels.length - channelCount);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Restore backup as drafts?'),
        content: Text(
          '$matchCount match(es) will be added as drafts and '
          '$channelCount channel(s) as hidden, with '
          '${parsed.streamLinks.length} match line(s) and '
          '${parsed.channelLines.length} channel line(s).'
          '${skipped > 0 ? ' $skipped row(s) over the $cap limit will be skipped.' : ''} '
          'Rows already restored from this backup are skipped. '
          'Existing data is not changed or deleted.',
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
      _cancelRequested = false;
      _status = null;
      _progress = 'Starting restore…';
    });
    var restoredMatches = 0;
    var restoredChannels = 0;
    var restoredLines = 0;
    var skippedExisting = 0;
    final total = matchCount + channelCount;
    var done = 0;
    void reportProgress() {
      if (mounted) {
        setState(() => _progress = 'Restoring $done of $total…');
      }
    }

    try {
      final db = Supabase.instance.client;
      final linksByMatch = <String, List<Map<String, dynamic>>>{};
      for (final link in parsed.streamLinks) {
        final parent = '${link['match_id'] ?? ''}';
        if (parent.isNotEmpty) {
          linksByMatch.putIfAbsent(parent, () => []).add(link);
        }
      }
      final linesByChannel = <String, List<Map<String, dynamic>>>{};
      for (final line in parsed.channelLines) {
        final parent = '${line['channel_id'] ?? ''}';
        if (parent.isNotEmpty) {
          linesByChannel.putIfAbsent(parent, () => []).add(line);
        }
      }
      for (final match in parsed.matches.take(cap)) {
        if (_cancelRequested) break;
        final identity = '${match['id'] ?? ''}'.isNotEmpty
            ? '${match['id']}'
            : '${match['home_team']}|${match['away_team']}|${match['kickoff_at']}';
        final newId = restoreIdFor('match', identity);
        final inserted = await db
            .from('matches')
            .upsert(
              {
                'id': newId,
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
              },
              onConflict: 'id',
              ignoreDuplicates: true,
            )
            .select('id')
            .timeout(const Duration(seconds: 12));
        if (inserted.isEmpty) {
          skippedExisting++;
        } else {
          restoredMatches++;
          final links = linksByMatch['${match['id'] ?? ''}'] ?? const [];
          if (links.isNotEmpty) {
            final payload = [
              for (final link in links)
                {
                  'id': restoreIdFor(
                    'stream_link',
                    '${link['id'] ?? link['stream_url']}',
                  ),
                  'match_id': newId,
                  'label': link['label'] ?? 'Server 1',
                  'resolution': link['label'] ?? 'Server 1',
                  'stream_type': link['stream_type'] ?? 'auto',
                  'stream_url': link['stream_url'],
                  'referer': link['referer'],
                  'origin': link['origin'],
                  'key_id': link['key_id'],
                  'key_data': link['key_data'],
                  'is_active': true,
                  'sort_order': link['sort_order'] ?? 0,
                },
            ];
            await db
                .from('stream_links')
                .upsert(payload, onConflict: 'id', ignoreDuplicates: true)
                .timeout(const Duration(seconds: 15));
            restoredLines += payload.length;
          }
        }
        done++;
        reportProgress();
      }
      for (final channel in parsed.channels.take(cap)) {
        if (_cancelRequested) break;
        final identity = '${channel['id'] ?? channel['name']}';
        final lines = (linesByChannel['${channel['id'] ?? ''}'] ??
                const <Map<String, dynamic>>[])
            .take(100)
            .toList();
        await db
            .rpc(
              'save_channel_editor',
              params: {
                'p_channel_id': null,
                // Stable request id: retrying this restore adopts the
                // channel created last time instead of duplicating (A-4).
                'p_request_id': restoreIdFor('channel', identity),
                'p_fields': {
                  'name': '${channel['name'] ?? 'Channel'} (restored)',
                  'category': channel['category'] ?? 'General TV',
                  'image_url': channel['image_url'],
                  'sort_order': channel['sort_order'] ?? 0,
                  'is_active': false,
                },
                'p_lines': lines.isEmpty
                    ? [
                        {
                          'label': 'Server 1',
                          'stream_url': restorePlaceholderStreamUrl,
                          'sort_order': 0,
                        },
                      ]
                    : [
                        for (final line in lines)
                          {
                            'label': line['label'] ?? 'Server 1',
                            'stream_url': line['stream_url'],
                            'stream_type': line['stream_type'] ?? 'auto',
                            'referer': line['referer'],
                            'origin': line['origin'],
                            'key_id': line['key_id'],
                            'key_data': line['key_data'],
                            'sort_order': line['sort_order'] ?? 0,
                          },
                      ],
                'p_removed_ids': <String>[],
              },
            )
            .timeout(const Duration(seconds: 15));
        restoredChannels++;
        restoredLines += lines.length;
        done++;
        reportProgress();
      }
      if (mounted) {
        setState(
          () => _status =
              '${_cancelRequested ? 'Restore cancelled. ' : ''}'
              'Restored $restoredMatches draft match(es), '
              '$restoredChannels hidden channel(s) and $restoredLines '
              'line(s)${skippedExisting > 0 ? '; $skippedExisting already restored, skipped' : ''}. '
              'Review before publishing.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _status =
              'Restore stopped after $restoredMatches match(es) / '
              '$restoredChannels channel(s). Nothing was published. '
              'Restoring again skips rows already done.',
        );
        showAdminError(context, 'Restore failed part-way.', error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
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
            'Full backup includes stream lines and keys. The no-secrets '
            'backup is metadata only. Restore adds drafts/hidden rows only.',
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                onPressed: _busy ? null : () => _export(includeSecrets: false),
                icon: const Icon(Icons.download_outlined),
                label: const Text('Copy backup (metadata only)'),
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
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : _restore,
                  icon: _busy
                      ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.restore_outlined),
                  label: const Text('Restore as drafts'),
                ),
              ),
              if (_busy) ...[
                const SizedBox(width: 8),
                OutlinedButton(
                  onPressed: () =>
                      setState(() => _cancelRequested = true),
                  child: const Text('Cancel'),
                ),
              ],
            ],
          ),
          if (_progress != null) ...[
            const SizedBox(height: 12),
            Semantics(liveRegion: true, child: Text(_progress!)),
          ],
          if (_status != null) ...[
            const SizedBox(height: 12),
            Semantics(liveRegion: true, child: Text(_status!)),
          ],
        ],
      ),
    ),
  );
}
