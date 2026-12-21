import 'dart:async';
import '../services/error_logging.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../services/connected_channel_source.dart';
import '../services/line_share_payload.dart';
import '../widgets/line_share_sheet.dart';
import '../widgets/repository_match_card.dart';
import '../widgets/admin_feedback.dart';
import '../widgets/secret_text.dart';
import 'repository_channel_updates_page.dart';

class RepositoryMatchesPage extends StatefulWidget {
  const RepositoryMatchesPage({super.key, this.onMutated});
  final VoidCallback? onMutated;
  @override
  State<RepositoryMatchesPage> createState() => _RepositoryMatchesPageState();
}

class _RepositoryMatchesPageState extends State<RepositoryMatchesPage> {
  final source = ConnectedChannelSource(source: 'repository');
  final search = TextEditingController();
  Timer? debounce;
  int page = 0;
  int pageSize = 100;
  static const _backendPageSize = 100;
  bool working = false;
  final _openingDetails = <Object?>{};
  late Future<Map<String, dynamic>> catalog = load();
  Future<Map<String, dynamic>> load() =>
      source.request('catalog', {
        'query': search.text.trim(),
        'page': AdminSubPaging.backendPage(page, pageSize, _backendPageSize),
      });
  void refresh() {
    if (mounted) setState(() { catalog = load(); });
  }

  @override
  void dispose() {
    debounce?.cancel();
    search.dispose();
    super.dispose();
  }

  void notice(String value) {
    if (mounted)
      (ScaffoldMessenger.of(context)..hideCurrentSnackBar())
          .showSnackBar(SnackBar(content: Text(value)));
  }

  Future<void> copyField(String value, {bool secret = false}) async {
    if (secret && !await confirmSecretCopy(context)) return;
    Clipboard.setData(ClipboardData(text: value)).then(
      (_) => notice('Copied.'),
      onError: (_) {
        if (!mounted) return;
        showDialog<void>(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('Copy line'),
            content: SingleChildScrollView(child: SelectableText(value)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Close'),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget copyMenu(Map line, String matchName) => PopupMenuButton<String>(
        tooltip: 'Copy line',
        icon: const Icon(Icons.copy),
        onSelected: (field) {
          if (field == 'telegram') {
            showLineShareSheet(context, LineSharePayload(matchName, [line]));
            return;
          }
          copyField(
            field == 'all'
                ? LineSharePayload.details(line)
                : line[field]?.toString() ?? '',
            secret: field == 'all' || lineHasSecret(line),
          );
        },
        itemBuilder: (_) => [
          const PopupMenuItem(
              value: 'stream_url', child: Text('Copy stream URL')),
          const PopupMenuItem(
              value: 'all', child: Text('Copy all line details')),
          const PopupMenuItem(
              value: 'telegram', child: Text('Share to Telegram')),
          for (final pair in const {
            'referer': 'Referer',
            'origin': 'Origin',
            'key_id': 'Key ID',
            'key_data': 'Key Data',
          }.entries)
            if (line[pair.key]?.toString().isNotEmpty == true)
              PopupMenuItem(value: pair.key, child: Text('Copy ${pair.value}')),
        ],
      );
  Future<void> sync() async {
    if (working) return;
    setState(() => working = true);
    try {
      final result = await source.request('sync');
      if (kIsWeb) widget.onMutated?.call();
      {
        refresh();
        if (result['busy'] == true) {
          notice('Sync is already running. Refresh to see the result.');
        } else if (result['retention_status'] == 'unavailable') {
          notice('Matches synced. Finished-match cleanup will retry on the next sync.');
        } else {
          final expired = (result['expired_count'] as num?)?.toInt() ?? 0;
          notice(expired > 0
              ? 'Matches synced. Removed $expired finished repository matches.'
              : 'Repository matches synced.');
        }
      }
    } catch (error, stack) {
      logCaughtError('repository matches page', error, stack);
      notice('Source check unavailable. The last complete catalog was kept.');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> details(Map row) async {
    if (!_openingDetails.add(row['id'])) return;
    try {
      final data = await source.request('details', {'entry_id': row['id']});
      if (!mounted) return;
      final entry = data['entry'];
      final lines = ((entry is Map ? entry['streams'] : null) as List? ??
              const [])
          .whereType<Map>()
          .toList();
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (sheet) => SafeArea(
          child: SingleChildScrollView(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    row['name'].toString(),
                    style: Theme.of(sheet).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  if (lines.isNotEmpty)
                    OutlinedButton.icon(
                        onPressed: () => showLineShareSheet(sheet,
                            LineSharePayload(row['name'].toString(), lines)),
                        icon: const Icon(Icons.share),
                        label: const Text('Share all lines')),
                  for (final line in lines)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(line['label']?.toString() ?? 'Line'),
                      subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(
                        line['configuration_status'] == 'requires_drm'
                            ? 'Needs DRM configuration'
                            : '${line['stream_type']?.toString().toUpperCase()} • Video not yet verified',
                      ),
                        for (final field in const {'key_id': 'Key ID', 'key_data': 'Key Data'}.entries)
                          if (line[field.key]?.toString().isNotEmpty == true)
                            SecretText(label: field.value, value: line[field.key].toString()),
                      ]),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          copyMenu(line, row['name'].toString()),
                        ],
                      ),
                    ),
                  if (lines.isEmpty)
                    const Text(
                      'The source has not published a native video line for this match.',
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    } catch (error, stack) {
      logCaughtError('repository matches page', error, stack);
      notice('Could not load match lines.');
    } finally {
      _openingDetails.remove(row['id']);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Source repository matches'),
          actions: [
            IconButton(
              tooltip: 'Sync matches',
              onPressed: working ? null : () => sync(),
              icon: const Icon(Icons.sync),
            ),
            PopupMenuButton<String>(
              tooltip: 'More actions',
              onSelected: (_) => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const RepositoryChannelUpdatesPage(),
                ),
              ),
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'imports',
                  child: Text('Channel source updates'),
                ),
              ],
            ),
          ],
        ),
        body: AdminMaxWidth(child: FutureBuilder<Map<String, dynamic>>(
          future: catalog,
          builder: (context, snapshot) {
            if (snapshot.hasError && !snapshot.hasData)
              return AdminErrorPanel(
                message:
                    'Could not load source matches. Check your connection and retry.',
                onRetry: refresh,
                retryLabel: 'Retry loading matches',
              );
            if (!snapshot.hasData)
              return const Center(child: CircularProgressIndicator());
            final data = snapshot.data!;
            final state = data['state'] is Map ? data['state'] as Map : const {};
            final allRows = (data['entries'] as List? ?? const []).whereType<Map>().toList();
            allRows.sort(
              (a, b) => ((a['event_meta'] as Map?)?['kickoff_at']?.toString() ??
                      '9999')
                  .compareTo(
                (b['event_meta'] as Map?)?['kickoff_at']?.toString() ?? '9999',
              ),
            );
            final rows =
                AdminSubPaging.slice(allRows, page, pageSize, _backendPageSize);
            return Column(
              children: [
                SwitchListTile.adaptive(
                  dense: true,
                  title: const Text(
                    'Auto-sync every 5 minutes',
                    style: TextStyle(fontSize: 12),
                  ),
                  subtitle: Text(
                    '${state['status']} • ${data['total']} football matches',
                    style: const TextStyle(fontSize: 12),
                  ),
                  value: state['enabled'] == true,
                  onChanged: working
                      ? null
                      : (value) async {
                          final ok = await showDialog<bool>(
                            context: context,
                            builder: (dialog) => AlertDialog(
                              title: Text(value
                                  ? 'Turn on auto-sync?'
                                  : 'Turn off auto-sync?'),
                              actions: [
                                TextButton(
                                    onPressed: () =>
                                        Navigator.pop(dialog, false),
                                    child: const Text('Cancel')),
                                FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(dialog, true),
                                    child: const Text('Confirm')),
                              ],
                            ),
                          );
                          if (ok != true || !mounted) return;
                          setState(() => working = true);
                          try {
                            await source
                                .request('settings', {'enabled': value});
                            if (kIsWeb) widget.onMutated?.call();
                            refresh();
                          } catch (error, stack) {
                            logCaughtError('repository matches page', error, stack);
                            notice('Could not change auto-sync. Refresh and retry.');
                          } finally {
                            if (mounted) setState(() => working = false);
                          }
                        },
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: TextField(
                    controller: search,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Search teams or leagues',
                      prefixIcon: const Icon(Icons.search),
                      isDense: true,
                      suffixIcon: search.text.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close),
                              onPressed: () {
                                search.clear();
                                page = 0;
                                refresh();
                              },
                            ),
                    ),
                    onChanged: (_) {
                      setState(() {});
                      debounce?.cancel();
                      debounce = Timer(const Duration(milliseconds: 300), () {
                        page = 0;
                        refresh();
                      });
                    },
                  ),
                ),
                if (working ||
                    snapshot.connectionState == ConnectionState.waiting ||
                    snapshot.hasError)
                  const LinearProgressIndicator(),
                Expanded(
                  child: RefreshIndicator(
                    onRefresh: () async {
                      refresh();
                      await catalog;
                    },
                    child: ListView.builder(
                      itemCount: rows.isEmpty ? 1 : rows.length,
                      itemBuilder: (_, i) {
                        if (rows.isEmpty)
                          return const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text(
                              'No published football fixtures. Try Sync matches.',
                            ),
                          );
                        final row = rows[i];
                        return RepositoryMatchCard(
                          entry: Map<String, dynamic>.from(row),
                          onViewLines: () => details(row),
                        );
                      },
                    ),
                  ),
                ),
                AdminPagination(
                  page: page,
                  pageSize: pageSize,
                  total: (data['total'] as num?)?.toInt() ?? 0,
                  shown: rows.length,
                  onPage: (value) {
                    final backendChanged = AdminSubPaging.backendPage(
                            value, pageSize, _backendPageSize) !=
                        AdminSubPaging.backendPage(
                            page, pageSize, _backendPageSize);
                    page = value;
                    if (backendChanged) {
                      refresh();
                    } else {
                      setState(() {});
                    }
                  },
                  onPageSize: (value) {
                    page = 0;
                    pageSize = value;
                    refresh();
                  },
                ),
              ],
            );
          },
        )),
      );
}
