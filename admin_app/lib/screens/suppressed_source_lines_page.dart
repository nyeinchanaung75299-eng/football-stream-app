import 'package:flutter/material.dart';
import '../services/error_logging.dart';

import '../widgets/admin_feedback.dart';
import '../services/myanmar_time.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

/// A deleted imported line is suppressed until an admin explicitly allows it.
/// This page never restores a stream URL directly or affects healthy siblings.
class SuppressedSourceLinesPage extends StatefulWidget {
  const SuppressedSourceLinesPage({super.key});

  @override
  State<SuppressedSourceLinesPage> createState() =>
      _SuppressedSourceLinesPageState();
}

class _SuppressedSourceLinesPageState extends State<SuppressedSourceLinesPage> {
  late Future<List<Map<String, dynamic>>> _rows = _load();
  String? _busyKey;
  int _limit = 200; // A3-40: load-more, never a silent cap
  int _shown = 50;
  String _query = '';
  final _search = TextEditingController();
  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    var query = Supabase.instance.client
        .from('channel_source_line_suppressions')
        .select(
          'entry_id,channel_id,source_line_id,deleted_at,'
          'channels(name),channel_source_catalog(name)',
        );
    // A-18: search the server by line id, not only loaded rows.
    final term = _query.replaceAll(RegExp(r'[%_,()]'), '');
    if (term.isNotEmpty) {
      query = query.or('source_line_id.ilike.%$term%,entry_id.ilike.%$term%');
    }
    final rows = await query
        .order('deleted_at', ascending: false)
        .limit(_limit)
        .timeout(const Duration(seconds: 15));
    return List<Map<String, dynamic>>.from(rows);
  }

  void _refresh() => setState(() => _rows = _load());

  Future<void> _allowAgain(Map<String, dynamic> line) async {
    final entry = line['entry_id']?.toString() ?? '';
    final channel = line['channel_id']?.toString() ?? '';
    final sourceLine = line['source_line_id']?.toString() ?? '';
    if (entry.isEmpty || channel.isEmpty || sourceLine.isEmpty) return;
    final key = '$entry:$channel:$sourceLine';
    if (_busyKey != null) return;

    final name =
        (line['channels'] is Map ? (line['channels'] as Map)['name'] : null)
            ?.toString() ??
        channel;
    final proceed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Allow source line again?'),
        content: Text(
          '$name • $sourceLine\n\n'
          'This removes the deletion block for only this source line. '
          'The next normal catalog sync may restore it. '
          'Other deleted lines stay blocked.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Allow again'),
          ),
        ],
      ),
    );
    if (proceed != true || !mounted) return;
    setState(() => _busyKey = key);
    try {
      final deleted = await Supabase.instance.client
          .from('channel_source_line_suppressions')
          .delete()
          .eq('entry_id', entry)
          .eq('channel_id', channel)
          .eq('source_line_id', sourceLine)
          .select('source_line_id')
          .timeout(const Duration(seconds: 15));
      if (!mounted) return;
      if (deleted.isEmpty) {
        showAdminMessage(
          context,
          'No permission or line already allowed. Refresh and check.',
        );
      } else {
        showAdminMessage(
          context,
          'Allowed again. The next source sync can restore this line.',
          actionLabel: 'Undo',
          onAction: () async {
            try {
              await Supabase.instance.client
                  .from('channel_source_line_suppressions')
                  .insert({
                'entry_id': entry,
                'channel_id': channel,
                'source_line_id': sourceLine,
                if (line['deleted_at'] != null)
                  'deleted_at': line['deleted_at'],
              }).timeout(const Duration(seconds: 15));
              if (mounted) {
                showAdminMessage(context, 'Deletion block restored.');
                _refresh();
              }
            } catch (error, stack) {
              logCaughtError('suppressed source lines page', error, stack);
              if (mounted) {
                showAdminMessage(
                  context,
                  'Could not restore the deletion block. Refresh and check.',
                );
              }
            }
          },
        );
      }
      _refresh();
    } catch (error, stack) {
      logCaughtError('suppressed source lines page', error, stack);
      if (mounted) {
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
          const SnackBar(
          content: Text('Could not allow this line. Check admin access.'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busyKey = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('Deleted source lines'),
      actions: [
        IconButton(
          tooltip: 'Refresh deleted line list',
          onPressed: _refresh,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ],
    ),
    body: AdminMaxWidth(
      child: FutureBuilder<List<Map<String, dynamic>>>(
      future: _rows,
      builder: (context, snapshot) {
        if (!snapshot.hasData && !snapshot.hasError) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError && !snapshot.hasData) {
          return AdminErrorPanel(
            message: 'Could not load deleted lines. Check your connection and retry.',
            onRetry: _refresh,
            retryLabel: 'Retry loading deleted lines',
          );
        }
        final allLines = snapshot.data!;
          final lines = _query.isEmpty
              ? allLines
              : allLines
                    .where(
                      (line) =>
            '${(line['channels'] as Map?)?['name']} ${(line['channel_source_catalog'] as Map?)?['name']} ${line['source_line_id']}'
                              .toLowerCase()
                              .contains(_query),
                    )
                    .toList();
        return RefreshIndicator(
            onRefresh: () async {
              _refresh();
              await _rows;
            },
          child: ListView(
            padding: const EdgeInsets.all(14),
            children: [
              if (snapshot.connectionState == ConnectionState.waiting ||
                  snapshot.hasError)
                const LinearProgressIndicator(),
              const Text(
                'Synced lines you deleted stay blocked by default. '
                'Allow again only if the deletion was a mistake. '
                'The line can return on the next normal sync; '
                'healthy lines continue updating.',
              ),
              const SizedBox(height: 12),
              if (snapshot.hasError)
                  const ListTile(
                    leading: Icon(Icons.cloud_off_outlined),
                    title: Text('Refresh failed — showing saved list'),
                  ),
              TextField(
                controller: _search,
                  autocorrect: false,
                  enableSuggestions: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                    hintText: 'Search line ID (Enter) or loaded names',
                    isDense: true,
                  prefixIcon: const Icon(Icons.search),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(() {
                              _search.clear();
                              _query = '';
                              _shown = 50;
                            }),
                          ),
                  ),
                  onSubmitted: (v) => setState(() {
                    _query = v.trim().toLowerCase();
                    _shown = 50;
                    _rows = _load();
                  }),
                  onChanged: (v) => setState(() {
                    _query = v.trim().toLowerCase();
                    _shown = 50;
                  }),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      '${lines.length} of ${allLines.length} deleted lines${allLines.length >= _limit ? ' (more may exist)' : ''}',
                      style: const TextStyle(fontSize: 12),
                    ),
                ),
              ),
              if (lines.isEmpty && _query.isNotEmpty)
                  ListTile(
                    title: const Text('No matching deleted lines'),
                    trailing: TextButton(
                      onPressed: () => setState(() {
                        _search.clear();
                        _query = '';
                        _shown = 50;
                      }),
                      child: const Text('Clear search'),
                    ),
                  ),
              if (lines.isEmpty && _query.isEmpty)
                const ListTile(
                  leading: Icon(Icons.check_circle_outline),
                  title: Text('No suppressed source lines'),
                    subtitle: Text(
                      'Future deleted synced lines will be listed here.',
                ),
                  ),
                for (final line in lines.take(_shown))
                Card(
                  child: ListTile(
                    title: Text(
                      (line['channels'] is Map
                              ? (line['channels'] as Map)['name']
                                    : null)
                                ?.toString() ??
                            line['channel_id']?.toString() ??
                            'Channel',
                    ),
                    subtitle: Text(
                        'Source: ${(line['channel_source_catalog'] is Map ? (line['channel_source_catalog'] as Map)['name'] : null) ?? line['entry_id']}\n'
                      'Line ID: ${line['source_line_id']}\n'
                      'Deleted: ${DateTime.tryParse(line['deleted_at']?.toString() ?? '') == null ? 'unknown' : myanmarLabel(DateTime.parse(line['deleted_at'].toString()))}',
                    ),
                    isThreeLine: true,
                    trailing: TextButton(
                      onPressed: _busyKey == null
                          ? () => _allowAgain(line)
                          : null,
                      child: const Text('Allow again'),
                    ),
                  ),
                ),
                if (lines.length > _shown)
                  TextButton(
                    onPressed: () => setState(() => _shown += 50),
                    child: Text(
                      'Show more (${lines.length - _shown} remaining)',
                    ),
                  ),
                if (allLines.length >= _limit)
                  TextButton(
                    onPressed: () => setState(() {
                      _limit += 200;
                      _rows = _load();
                    }),
                    child: const Text('Load more deleted lines'),
                  ),
            ],
          ),
        );
      },
      ),
    ),
  );
}
