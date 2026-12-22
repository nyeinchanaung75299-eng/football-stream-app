import '../widgets/unsaved_changes_guard.dart';
import '../widgets/playback_key_field.dart';

import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/resilient_logo.dart';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/channel_source_service.dart';
import '../services/error_logging.dart';
import '../services/channel_group_order_service.dart';
import 'channel_group_order_page.dart';
import '../widgets/channel_search_field.dart';
import '../widgets/admin_feedback.dart';
import '../source_line_validation.dart';
import 'live_links_page.dart';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import '../services/admin_improvements.dart';

const channelGroupPresets = <String>[
  'beIN Sports',
  'UFC',
  'Travel',
  'Sky Sports',
  'DAZN',
  'ESPN',
  'Ziggo Sport',
  'Eleven Sports',
  'Setanta Sports',
  'NBC / USA / Peacock',
  'Willow / Cricket',
  'Uncategorized',
  'TNT Sports',
  'Fubo',
  'FanCode',
  'CazéTV',
  'Arena Sports',
  'FOX Sports',
  'D Sports',
  'TSN',
  'SporTV',
  'SPOTV',
  'Premiere',
  'Premier Sports',
  'CBS Sports',
  'Sport 1 / 2',
  'Nova Sport',
  'Eurosport',
  'JOJ Sport',
  'ČT Sport',
  'Sportdigital',
  'NBA',
  'Tennis',
  'Willow Cricket',
  'Motorsports',
  'Combat Sports',
  'Regional Sports',
  'SportsStars',
  'M-Sports',
  'Monomax Sports',
  'RTVS Sport',
  'Events / Unverified',
  'General TV',
  'Movies & Entertainment',
  'Documentaries',
  'Music',
];

String catalogGroup(Map<String, dynamic> channel) {
  final value = channel['category']?.toString().trim() ?? '';
  return value.isEmpty ? 'Other' : value;
}

/// Dedicated new-channel form; existing channels stay unchanged until Save.
class ChannelUploadPage extends StatelessWidget {
  const ChannelUploadPage({super.key});

  @override
  Widget build(BuildContext context) => const _ChannelEditor();
}

class ChannelsPage extends StatefulWidget {
  const ChannelsPage({
    super.key,
    this.embedded = false,
    this.initialQuery = '',
  });
  final String initialQuery;

  /// Dashboard uses the same catalog in its persistent bottom navigation.
  /// Keep the standalone page for existing deep links and control cards.
  final bool embedded;

  @override
  State<ChannelsPage> createState() => _ChannelsPageState();
}

class _ChannelsPageState extends State<ChannelsPage> {
  final search = TextEditingController();
  String? addingChannelId;
  String selectedGroup = 'All';
  late Future<List<Map<String, dynamic>>> catalog = load();
  Future<List<Map<String, dynamic>>> load() =>
      ChannelSourceService(Supabase.instance.client).list();

  Map<String, int> groupPositions = const {};
  @override
  void initState() {
    super.initState();
    search.text = widget.initialQuery;
    _loadGroupPositions();
  }

  Future<void> _loadGroupPositions() async {
    try {
      final positions = await ChannelGroupOrderService(Supabase.instance.client)
          .positions();
      if (mounted) setState(() => groupPositions = positions);
    } catch (error, stack) {
      logCaughtError('channels page', error, stack);
      // Fall back to legacy preset ordering if the network is unavailable.
    }
  }

  Future<void> _reorderGroups() async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const ChannelGroupOrderPage()),
    );
    if (saved == true) {
      await _loadGroupPositions();
      refresh();
    }
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> addToMatch(Map<String, dynamic> channel) async {
    if (addingChannelId != null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => addingChannelId = channel['id'].toString());
    try {
      final selected = await ChannelSourceService(Supabase.instance.client)
          .select(channel);
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
        builder: (_) => LiveLinksPage(initialChannel: selected),
        ),
      );
    } catch (error, stack) {
      logCaughtError('channels page', error, stack);
      if (mounted)
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
          const SnackBar(
            content: Text('Could not load this channel. Please retry.'),
          ),
        );
    } finally {
      if (mounted) setState(() => addingChannelId = null);
    }
  }

  void refresh() {
    setState(() {
      catalog = load();
    });
    _loadGroupPositions();
  }

  Future<void> deleteChannel(Map<String, dynamic> channel) async {
    if (addingChannelId != null) return;
    final id = channel['id']?.toString();
    if (id == null || id.isEmpty) return;
    final name = channel['name']?.toString() ?? 'this channel';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Delete TV channel?'),
        content: Text(
          'Delete "$name" and its stream lines? Linked match lines are also removed and cannot be restored by Undo.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            style: destructiveFilledStyle(dialog),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => addingChannelId = id);
    try {
      final db = Supabase.instance.client;
      final channelRows = await db
          .from('channels')
          .select(
            'id,name,category,image_url,is_active,sort_order,category_locked,image_locked',
          )
          .eq('id', id)
          .timeout(const Duration(seconds: 12));
      final lineRows = <Map<String, dynamic>>[];
      for (var offset = 0;; offset += 500) {
        final page = await db
            .from('channel_lines')
            .select(
              'id,channel_id,label,stream_url,stream_type,referer,origin,key_id,key_data,sort_order,is_active,configuration_status',
            )
            .eq('channel_id', id)
            .order('id')
            .range(offset, offset + 499)
            .timeout(const Duration(seconds: 12));
        lineRows.addAll(List<Map<String, dynamic>>.from(page));
        if (page.length < 500) break;
      }
      final deleted = await db
          .from('channels')
          .delete()
          .eq('id', id)
          .select('id')
          .timeout(const Duration(seconds: 12));
      if (deleted.isEmpty) {
        throw StateError('Delete was not confirmed.');
      }
      if (mounted) {
        refresh();
        showAdminMessage(
          context,
          'Channel deleted. Undo restores channel + its lines only; linked match lines are not restored.',
          actionLabel: 'Undo',
          onAction: () async {
          try {
            await db
                .from('channels')
                  .upsert(
                    List<Map<String, dynamic>>.from(channelRows),
                    onConflict: 'id',
                    ignoreDuplicates: true,
                  )
                .timeout(const Duration(seconds: 12));
            if (lineRows.isNotEmpty) {
              await db
                  .from('channel_lines')
                    .upsert(lineRows, onConflict: 'id', ignoreDuplicates: true)
                  .timeout(const Duration(seconds: 12));
            }
            if (mounted) refresh();
          } catch (error) {
            if (mounted) {
              showAdminError(
                  context,
                  'Could not restore the channel.',
                  error,
                );
            }
          }
          },
        );
      }
    } catch (error) {
      if (mounted) {
        showAdminError(
          context,
          'Could not delete channel. Please retry.',
          error,
        );
      }
    } finally {
      if (mounted) setState(() => addingChannelId = null);
    }
  }

  Future<void> edit([Map<String, dynamic>? channel]) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => _ChannelEditor(channel: channel)),
    );
    if (saved == true && mounted) refresh();
  }

  // #83 Clone: prefilled copy (new id, lines without ids) for review.
  Future<void> clone(Map<String, dynamic> channel) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => _ChannelEditor(cloneFrom: channel)),
    );
    if (saved == true && mounted) refresh();
  }

  @override
  Widget build(BuildContext context) {
    final content = Column(
      children: [
        if (widget.embedded) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'My Channels',
                    style: Theme.of(context).textTheme.titleLarge
                        ?.copyWith(fontWeight: FontWeight.w900),
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh channels',
                  onPressed: refresh,
                  icon: const Icon(Icons.refresh_rounded),
                ),
                IconButton(
                  tooltip: 'Reorder channel groups',
                  onPressed: _reorderGroups,
                  icon: const Icon(Icons.swap_vert_rounded),
                ),
              ],
            ),
          ),
          const SizedBox(height: 4),
        ],
        ChannelSearchField(
          controller: search,
          onChanged: (_) => setState(() {}),
        ),
        Expanded(
          child: FutureBuilder<List<Map<String, dynamic>>>(
            future: catalog,
            builder: (context, snapshot) {
              if (!snapshot.hasData && !snapshot.hasError) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError && !snapshot.hasData) {
                return AdminErrorPanel(
                  message: 'Could not load channels. Check your connection and retry.',
                  onRetry: refresh,
                  retryLabel: 'Retry loading channels',
                );
              }
              if (snapshot.data!.isEmpty) {
                return const Center(child: Text('No channels yet.'));
              }
              final groupCounts = <String, int>{};
              for (final channel in snapshot.data!) {
                final group = catalogGroup(channel);
                groupCounts[group] = (groupCounts[group] ?? 0) + 1;
              }
              final availableGroups = groupCounts.keys.toList()
                ..sort((a, b) {
                  final ai = channelGroupPresets.indexOf(a);
                  final bi = channelGroupPresets.indexOf(b);
                  final ar = groupPositions[a] ?? (ai < 0 ? 999 : ai);
                  final br = groupPositions[b] ?? (bi < 0 ? 999 : bi);
                  return ar.compareTo(br) != 0
                      ? ar.compareTo(br)
                      : a.compareTo(b);
                });
              final activeGroup = groupCounts.containsKey(selectedGroup)
                  ? selectedGroup
                  : 'All';
              final rows = snapshot.data!
                  .where(
                    (r) =>
                      channelMatchesSearch(r, search.text) &&
                        (activeGroup == 'All' ||
                            catalogGroup(r) == activeGroup),
                  )
                  .toList();
              final groupRanks = {
                for (var i = 0; i < availableGroups.length; i++)
                  availableGroups[i]: i,
              };
              final filteredCounts = <String, int>{};
              for (final r in rows) {
                final g = catalogGroup(r);
                filteredCounts[g] = (filteredCounts[g] ?? 0) + 1;
              }
              rows.sort((a, b) {
                final byGroup = (groupRanks[catalogGroup(a)] ?? 9999).compareTo(
                  groupRanks[catalogGroup(b)] ?? 9999,
                );
                if (byGroup != 0) return byGroup;
                final byOrder = ((a['sort_order'] as num?)?.toInt() ?? 0)
                    .compareTo((b['sort_order'] as num?)?.toInt() ?? 0);
                return byOrder != 0
                    ? byOrder
                    : (a['name']?.toString() ?? '').compareTo(
                        b['name']?.toString() ?? '',
                      );
              });
              return Column(
                children: [
                  if (snapshot.connectionState == ConnectionState.waiting ||
                      snapshot.hasError)
                    const LinearProgressIndicator(),
                  SizedBox(
                    height: 40,
                    child: ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final group in [
                          'All',
                          ...availableGroups.where((group) => group != 'All'),
                        ])
                            Padding(
                              padding: const EdgeInsets.only(right: 7),
                              child: ChoiceChip(
                              label: Text(
                                group == 'All'
                                    ? 'All (${snapshot.data!.length})'
                                    : '$group (${groupCounts[group]})',
                              ),
                                selected: activeGroup == group,
                                onSelected: (_) =>
                                    setState(() => selectedGroup = group),
                              ),
                            ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          '${rows.length} ${rows.length == 1 ? 'channel' : 'channels'}'
                          '${activeGroup == 'All' ? '' : ' in $activeGroup'}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: rows.isEmpty
                        ? Center(
                            child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('No matching channels.'),
                              TextButton(
                                onPressed: () => setState(() {
                                  search.clear();
                                  selectedGroup = 'All';
                                }),
                                child: const Text('Clear filters'),
                              ),
                            ],
                            ),
                          )
                        : RefreshIndicator(
                            onRefresh: () async {
                              refresh();
                              await catalog;
                            },
                            child: ListView.builder(
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 80),
                            itemCount: rows.length,
                            itemBuilder: (context, index) {
                              final row = rows[index];
                                final image =
                                    row['image_url']?.toString() ?? '';
                              final logoIssue = logoProblem(image);
                              final group = catalogGroup(row);
                                final showHeading =
                                    index == 0 ||
                                  catalogGroup(rows[index - 1]) != group;
                              return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                children: [
                                  if (showHeading)
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                          7,
                                          10,
                                          7,
                                          7,
                                        ),
                                      child: Text(
                                        '$group (${filteredCounts[group] ?? 0})',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium
                                            ?.copyWith(
                                                fontWeight: FontWeight.w800,
                                              ),
                                      ),
                                    ),
                                  Card(
                                    child: ListTile(
                                      enabled: addingChannelId == null,
                                      leading: image.startsWith('https://')
                                          ? ResilientLogo(
                                              value: image,
                                                channelId: row['id']
                                                    ?.toString(),
                                              width: 44,
                                              height: 36,
                                              fit: BoxFit.contain,
                                              fallback: const Icon(Icons.tv),
                                            )
                                          : const Icon(Icons.tv),
                                        title: Text(
                                          row['name']?.toString() ?? '',
                                        ),
                                      subtitle: Text(
                                          '${row['category']} • ${row['is_active'] == true ? 'Visible' : 'Hidden'}'
                                          '${logoIssue == null ? '' : ' • ⚠ $logoIssue'}',
                                      ),
                                        trailing:
                                            addingChannelId ==
                                              row['id'].toString()
                                          ? const SizedBox(
                                              width: 22,
                                              height: 22,
                                                child:
                                                    CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                    ),
                                            )
                                          : PopupMenuButton<String>(
                                              tooltip: 'Channel actions',
                                                enabled:
                                                    addingChannelId == null,
                                              onSelected: (action) {
                                                if (action == 'match') {
                                                  addToMatch(row);
                                                  } else if (action ==
                                                      'clone') {
                                                    clone(row);
                                                  } else if (action ==
                                                      'delete') {
                                                  deleteChannel(row);
                                                } else {
                                                  edit(row);
                                                }
                                              },
                                              itemBuilder: (_) => const [
                                                PopupMenuItem(
                                                  value: 'match',
                                                  child: Text('Add to match'),
                                                ),
                                                PopupMenuItem(
                                                  value: 'edit',
                                                  child: Text('Edit channel'),
                                                ),
                                                  PopupMenuItem(
                                                    value: 'clone',
                                                    child: Text(
                                                      'Clone channel',
                                                    ),
                                                  ),
                                                PopupMenuItem(
                                                  value: 'delete',
                                                    child: Text(
                                                      'Delete channel',
                                                    ),
                                                ),
                                              ],
                                            ),
                                      onTap: () => edit(row),
                                    ),
                                  ),
                                ],
                              );
                            },
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );

    return Scaffold(
      appBar: widget.embedded
          ? null
          : AppBar(
              title: const Text('Edit & Delete Channels'),
              actions: [
                IconButton(
                  tooltip: 'Reorder channel groups',
                  onPressed: _reorderGroups,
                  icon: const Icon(Icons.swap_vert_rounded),
                ),
                IconButton(
                  tooltip: 'Refresh channels',
                  onPressed: refresh,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: addingChannelId == null ? () => edit() : null,
        icon: const Icon(Icons.add),
        label: const Text('Add channel'),
      ),
      body: AdminMaxWidth(child: content),
    );
  }
}

class _Line {
  _Line([Map<String, dynamic>? row])
      : id = row?['id']?.toString(),
        originalUrl = row?['stream_url']?.toString() ?? '',
        original = Map<String, dynamic>.from(row ?? const {}),
        configurationStatus =
            row?['configuration_status']?.toString() ?? 'unverified',
        label = TextEditingController(
          text: row?['label']?.toString() ?? 'Server 1',
        ),
        url = TextEditingController(text: row?['stream_url']?.toString() ?? ''),
      referer = TextEditingController(text: row?['referer']?.toString() ?? ''),
        origin = TextEditingController(text: row?['origin']?.toString() ?? ''),
        keyId = TextEditingController(text: row?['key_id']?.toString() ?? ''),
      keyData = TextEditingController(text: row?['key_data']?.toString() ?? '');
  final String? id;
  final Map<String, dynamic> original;
  final String originalUrl, configurationStatus;
  final TextEditingController label, url, referer, origin, keyId, keyData;
  void dispose() {
    for (final field in [label, url, referer, origin, keyId, keyData]) {
      field.dispose();
    }
  }
}

class _ChannelEditor extends StatefulWidget {
  const _ChannelEditor({this.channel, this.cloneFrom});
  final Map<String, dynamic>? channel;

  /// #83: copy fields/lines from this channel into a brand-new one.
  final Map<String, dynamic>? cloneFrom;
  Map<String, dynamic>? get source => channel ?? cloneFrom;
  @override
  State<_ChannelEditor> createState() => _ChannelEditorState();
}

class _ChannelEditorState extends State<_ChannelEditor> {
  late final name = TextEditingController(
    text: widget.cloneFrom != null
        ? '${widget.cloneFrom?['name'] ?? 'Channel'} copy'
        : widget.channel?['name']?.toString(),
  );
  late final category = TextEditingController(
    text: widget.source?['category']?.toString(),
  );
  late final image = TextEditingController(
    text: widget.source?['image_url']?.toString(),
  );
  late final order = TextEditingController(
    text: widget.source?['sort_order']?.toString() ?? '0',
  );
  // A-20: a clone starts Hidden; publishing is a deliberate step.
  late bool active =
      widget.cloneFrom != null ? false : widget.source?['is_active'] != false;
  final _formExit = FormExitHandle();
  String originalState = "";
  String get formState => [
        name.text,
        category.text,
        image.text,
        order.text,
        active,
        for (final l in lines)
          [
            l.id,
            l.label.text,
            l.url.text,
            l.referer.text,
            l.origin.text,
            l.keyId.text,
        l.keyData.text,
      ],
      ].toString();
  final lines = <_Line>[];
  final removed = <_Line>[];
  bool loading = false, loadFailed = false, saving = false;
  // A3-9: stable idempotency key for this create attempt; retries reuse
  // it and the server adopts the channel the first attempt created.
  // Never adopt by name/category: a pre-existing channel with the same
  // name would be silently overwritten by the retry.
  final String _requestId = const Uuid().v4();
  final _form = GlobalKey<FormState>();
  final _nameFocus = FocusNode();
  final _categoryFocus = FocusNode();
  final _imageFocus = FocusNode();
  final _orderFocus = FocusNode();
  bool _manageLines = false;

  void addLine() {
    final labels = lines.map((line) => line.label.text.trim()).toSet();
    var number = 1;
    while (labels.contains('Server $number')) {
      number++;
    }
    setState(() => lines.add(_Line({'label': 'Server $number'})));
  }

  // #22 Bulk import: paste many lines (label | url, bare URL, or M3U).
  Future<void> bulkImport() async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Bulk add lines'),
        content: TextField(
          controller: controller,
          maxLines: 8,
          decoration: const InputDecoration(
            hintText: 'Server 1 | …/a.m3u8\n…/b.mpd',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, controller.text),
            child: const Text('Add lines'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (text == null || !mounted) return;
    // A-30: the untouched placeholder does not eat a cap slot.
    final placeholderOnly =
        lines.length == 1 && lines.first.url.text.trim().isEmpty;
    final existingCount = placeholderOnly ? 0 : lines.length;
    final cap = 100 - existingCount;
    final result = parseBulkLines(
      text,
      existingUrls: lines.map((l) => l.url.text.trim()),
      cap: cap < 0 ? 0 : cap,
    );
    if (result.lines.isEmpty) {
      notice(result.capped > 0
          ? 'Line limit reached (100). No lines were added.'
          : 'No new valid lines found in the pasted text.');
      return;
    }
    setState(() {
      if (placeholderOnly) {
        lines.first.dispose();
        lines.clear();
      }
      for (final bulk in result.lines) {
        lines.add(_Line({
          'label': bulk.label,
          'stream_url': bulk.url,
          if (bulk.referer.isNotEmpty) 'referer': bulk.referer,
          if (bulk.origin.isNotEmpty) 'origin': bulk.origin,
        }));
      }
    });
    notice(
      'Added ${result.lines.length} line(s)'
      '${result.duplicates > 0 ? ', skipped ${result.duplicates} duplicate' : ''}'
      '${result.invalid > 0 ? ', skipped ${result.invalid} invalid' : ''}'
      '${result.capped > 0 ? ', ${result.capped} over the 100-line limit' : ''}.',
    );
  }

  // #84 Reorder lines: priority order is saved as sort_order.
  void moveLine(int index, int delta) {
    final target = index + delta;
    if (saving || target < 0 || target >= lines.length) return;
    setState(() {
      final line = lines.removeAt(index);
      lines.insert(target, line);
    });
  }

  // #20 Line health auto-check before publish: probe new/changed lines
  // in parallel (capped), warn — never block — if any look unreachable.
  Future<bool> _confirmLineHealth() async {
    final targets = lines
        .where((l) => l.url.text.trim() != l.originalUrl)
        .take(8)
        .toList();
    if (targets.isEmpty) return true;
    // A-13: streamed probe — read at most the first chunk, then
    // cancel, so a server ignoring Range cannot make us download a
    // full stream. Four at a time, not eight.
    Future<String?> probe(_Line line) async {
      final client = http.Client();
      try {
        final request = http.Request('GET', Uri.parse(line.url.text.trim()))
          ..headers.addAll({
            'Range': 'bytes=0-1023',
            if (line.referer.text.trim().isNotEmpty)
              'Referer': line.referer.text.trim(),
            if (line.origin.text.trim().isNotEmpty)
              'Origin': line.origin.text.trim(),
          });
        final response =
            await client.send(request).timeout(const Duration(seconds: 4));
        final status = response.statusCode;
        // Cancel the body after the first bytes arrive.
        await response.stream
            .take(1)
            .drain<void>()
            .timeout(const Duration(seconds: 2), onTimeout: () {});
        return status < 400
            ? null
            : '${line.label.text.trim()} (HTTP $status)';
      } catch (error, stack) {
        logCaughtError('channel line probe', error, stack);
        return '${line.label.text.trim()} (unreachable)';
      } finally {
        client.close();
      }
    }

    final results = <String?>[];
    for (var i = 0; i < targets.length; i += 4) {
      results.addAll(await Future.wait(
          targets.skip(i).take(4).map(probe)));
    }
    final bad = results.whereType<String>().toList();
    if (bad.isEmpty || !mounted) return true;
    return await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('Some lines look unreachable'),
            content: Text(
              '${bad.join('\n')}\n\nThe check is reachability only; '
              'some servers block probes but still play. Save anyway?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Keep editing'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Save anyway'),
              ),
            ],
          ),
        ) ==
        true;
  }

  Future<void> removeLine(_Line line) async {
    if (saving || lines.length <= 1) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(
          'Remove ${line.label.text.trim().isEmpty ? 'this line' : line.label.text.trim()}?',
        ),
        content: const Text(
          'The line will be removed when you save the channel.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              style: destructiveFilledStyle(dialog),
            child: const Text('Remove line'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() {
      lines.remove(line);
      removed.add(line);
    });
  }

  @override
  void initState() {
    super.initState();
    if (widget.source == null) {
      lines.add(_Line());
    } else {
      loading = true;
      unawaited(loadLines());
    }
    originalState = formState;
  }

  int _loadGeneration = 0;
  Future<void> loadLines() async {
    // A2-10: concurrent loads replace, never duplicate editors.
    final generation = ++_loadGeneration;
    try {
      final rows = <Map<String, dynamic>>[];
      for (var offset = 0;; offset += 500) {
        final page = await Supabase.instance.client
            .from('channel_lines')
            .select(
              'id,label,stream_url,stream_type,referer,origin,key_id,key_data,sort_order,configuration_status',
            )
            .eq('channel_id', widget.source!['id'])
            .order('sort_order')
            .range(offset, offset + 499)
            .timeout(const Duration(seconds: 12));
        rows.addAll(List<Map<String, dynamic>>.from(page));
        if (page.length < 500) break;
      }
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        for (final old in lines) {
          old.dispose();
        }
        lines.clear();
        lines.addAll(
          rows.map(
            (row) => _Line(
              widget.cloneFrom == null
                    ? Map<String, dynamic>.from(row)
                    // Clone lines are new rows: strip ids/original snapshot.
                    : Map<String, dynamic>.from(row)
                ..remove('id')
                ..remove('sort_order'),
            ),
          ),
        );
        if (lines.isEmpty) lines.add(_Line());
        loading = false;
        loadFailed = false;
        originalState = formState;
      });
    } catch (error) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        loading = false;
        loadFailed = true;
      });
      notice('Could not load channel lines. Tap Retry to try again.');
    }
  }

  @override
  void dispose() {
    for (final field in [name, category, image, order]) {
      field.dispose();
    }
    for (final node in [_nameFocus, _categoryFocus, _imageFocus, _orderFocus]) {
      node.dispose();
    }
    for (final line in [...lines, ...removed]) {
      line.dispose();
    }
    _formExit.dispose();
    super.dispose();
  }

  bool valid(String value, {bool optional = false}) {
    if (optional && value.isEmpty) return true;
    final uri = Uri.tryParse(value);
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty;
  }

  void notice(String text) => (ScaffoldMessenger.of(
    context,
  )..hideCurrentSnackBar()).showSnackBar(SnackBar(content: Text(text)));
  Future<void> save() async {
    if (loading || loadFailed || saving) return;
    if (_form.currentState?.validate() != true) {
      // Reveal line-label errors and focus the first bad main field.
      if (!_manageLines) setState(() => _manageLines = true);
      if (name.text.trim().isEmpty) {
        _nameFocus.requestFocus();
      } else if (category.text.trim().isEmpty) {
        _categoryFocus.requestFocus();
      } else if (!valid(image.text.trim(), optional: true) ||
          (image.text.trim().isNotEmpty &&
              !image.text.trim().startsWith('https://'))) {
        _imageFocus.requestFocus();
      } else if (int.tryParse(order.text.trim()) == null) {
        _orderFocus.requestFocus();
      }
      return;
    }
    if (name.text.trim().isEmpty ||
        category.text.trim().isEmpty ||
        lines.isEmpty ||
        !valid(image.text.trim(), optional: true) ||
        (image.text.trim().isNotEmpty &&
            !image.text.trim().startsWith('https://')) ||
        lines.any(
          (line) =>
              line.label.text.trim().isEmpty ||
              !valid(line.url.text.trim()) ||
              !valid(line.referer.text.trim(), optional: true) ||
              !valid(line.origin.text.trim(), optional: true) ||
              manualClearKeyError(
                    streamType:
                        Uri.parse(line.url.text.trim()).path
                            .toLowerCase()
                            .endsWith('.mpd')
                        ? 'dash'
                        : 'auto',
                    keyId: line.keyId.text,
                    keyData: line.keyData.text,
                  ) !=
                  null,
        )) {
      notice(
        'Add a name, category and valid stream URL. ClearKey must be a valid DASH pair (32 hex chars each).',
      );
      return;
    }
    if (!await _confirmLineHealth() || !mounted) return;
    setState(() => saving = true);
    final db = Supabase.instance.client;
    try {
      final fields = {
        'name': name.text.trim(),
        'category': category.text.trim(),
        // A-18: only lock the category when the operator actually changed it.
        if (widget.channel == null ||
            category.text.trim() !=
                (widget.channel?['category']?.toString() ?? '').trim())
          'category_locked': true,
        'image_url': image.text.trim().isEmpty ? null : image.text.trim(),
        if (image.text.trim() !=
            (widget.channel?['image_url']?.toString() ?? '').trim())
          'image_locked': true,
        'sort_order': int.tryParse(order.text.trim()) ?? 0,
        'is_active': active,
      };
      final edits = <Map<String, dynamic>>[];
      for (var index = 0; index < lines.length; index++) {
        final line = lines[index];
        final url = line.url.text.trim();
        final path = Uri.parse(url).path.toLowerCase();
        final type = path.endsWith('.m3u8')
            ? 'hls'
            : path.endsWith('.mpd')
                ? 'dash'
                : path.endsWith('.mp4')
                    ? 'mp4'
                    : path.endsWith('.flv')
                        ? 'flv'
                        : 'auto';
        String? nullable(String text) =>
            text.trim().isEmpty ? null : text.trim();
        final values = <String, dynamic>{
          'label': line.label.text.trim(),
          'stream_url': url,
          'referer': nullable(line.referer.text),
          'origin': nullable(line.origin.text),
          'key_id': nullable(line.keyId.text),
          'key_data': nullable(line.keyData.text),
          // #84: list position is the saved priority order.
          'sort_order': index,
          'stream_type': url == line.originalUrl
              ? (line.original['stream_type'] ?? type)
              : type,
        };
        final changed = <String, dynamic>{
          if (line.id != null) 'id': line.id,
          for (final entry in values.entries)
            if (line.id == null || entry.value != line.original[entry.key])
              entry.key: entry.value,
        };
        if (line.id == null ||
            changed.keys.any(
              (key) => const {
                  'stream_url',
                  'stream_type',
                  'referer',
                  'origin',
                  'key_id',
                'key_data',
              }.contains(key),
            )) {
          changed['configuration_status'] = line.keyId.text.trim().isNotEmpty
              ? 'configured'
              : url == line.originalUrl
                  ? line.configurationStatus
                  : 'unverified';
        }
        edits.add(changed);
      }
      await db
          .rpc(
            'save_channel_editor',
            params: {
              'p_channel_id': widget.channel?['id'],
              'p_request_id': widget.channel == null ? _requestId : null,
              'p_fields': fields,
              'p_lines': edits,
              'p_removed_ids': removed
                  .map((line) => line.id)
                  .whereType<String>()
                  .toList(),
            },
          )
          .timeout(const Duration(seconds: 20));
      if (mounted) _formExit.savedPop(context, true);
    } catch (error) {
      if (mounted) {
        showAdminError(
          context,
          'Save was not confirmed. Retrying will reuse the channel if it was created.',
          error,
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => UnsavedChangesGuard(
      handle: _formExit,
      controllers: [
        name,
        category,
        image,
        order,
        for (final l in lines) ...[
          l.label,
          l.url,
          l.referer,
          l.origin,
          l.keyId,
        l.keyData,
      ],
      ],
      dirty: () => !loading && originalState != formState,
      busy: saving,
      child: Scaffold(
        appBar: AppBar(
        title: Text(
          widget.cloneFrom != null
              ? 'Clone Channel'
              : widget.channel == null
              ? 'Add Channel'
              : 'Edit Channel',
        ),
        ),
      bottomNavigationBar: loading || loadFailed
          ? null
          : SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 6, 16, 12),
          child: FilledButton(
            onPressed: saving ? null : save,
            child: Text(saving ? 'Saving…' : 'Save channel'),
          ),
        ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : loadFailed
            ? AdminErrorPanel(
              message: 'Could not load channel lines. Check your connection and retry.',
                onRetry: () {
                  setState(() => loading = true);
                  unawaited(loadLines());
                },
                retryLabel: 'Retry loading channel lines',
              )
          : AdminMaxWidth(
              child: Form(
                key: _form,
                child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  AdminTwoColumn(
                    first: TextFormField(
                    controller: name,
                    focusNode: _nameFocus,
                    enabled: !saving,
                    validator: (v) => (v ?? '').trim().isEmpty
                        ? 'Enter the channel name.'
                        : null,
                        decoration: const InputDecoration(
                          labelText: 'Channel name *',
                        ),
                    ),
                    second: TextFormField(
                    controller: category,
                    focusNode: _categoryFocus,
                    enabled: !saving,
                    validator: (v) => (v ?? '').trim().isEmpty
                        ? 'Enter or choose a channel group.'
                        : null,
                    decoration: InputDecoration(
                      labelText: 'Channel group *',
                      suffixIcon: PopupMenuButton<String>(
                        enabled: !saving,
                        tooltip: 'Choose a channel group',
                        icon: const Icon(Icons.arrow_drop_down),
                        onSelected: (group) => category.text = group,
                        itemBuilder: (_) => [
                          for (final group in channelGroupPresets)
                            PopupMenuItem(value: group, child: Text(group)),
                        ],
                      ),
                    ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: image,
                    focusNode: _imageFocus,
                    enabled: !saving,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    validator: (v) {
                      final text = (v ?? '').trim();
                      return text.isEmpty ||
                              (valid(text) && text.startsWith('https://'))
                          ? null
                          : 'Enter an HTTPS image URL.';
                    },
                    decoration: const InputDecoration(
                      labelText: 'Image URL (HTTPS)',
                    ),
                  ),
                  const SizedBox(height: 8),
                  AdminLogoPreview(
                      controller: image,
                      label: 'Channel logo preview',
                    ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: order,
                    focusNode: _orderFocus,
                    enabled: !saving,
                    keyboardType: TextInputType.number,
                    validator: (v) {
                      final value = int.tryParse((v ?? '').trim());
                      return value == null ||
                              value < -2147483648 ||
                              value > 2147483647
                          ? 'Enter a valid whole number.'
                          : null;
                    },
                    decoration: const InputDecoration(labelText: 'Order *'),
                  ),
                  SwitchListTile(
                    title: const Text('Visible to viewers'),
                    value: active,
                      onChanged: saving
                          ? null
                          : (value) => setState(() => active = value),
                  ),
                  for (var i = 0; i < lines.length; i++)
                    Card(
                      key: ObjectKey(lines[i]),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          children: [
                            TextFormField(
                              controller: lines[i].url,
                              enabled: !saving,
                              keyboardType: TextInputType.url,
                              autocorrect: false,
                              enableSuggestions: false,
                              validator: (v) => valid((v ?? '').trim())
                                  ? null
                                  : 'Enter a valid stream URL.',
                              decoration: const InputDecoration(
                                labelText: 'Stream URL (M3U8 / MPD / MP4) *',
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: lines[i].referer,
                              enabled: !saving,
                              keyboardType: TextInputType.url,
                              autocorrect: false,
                              enableSuggestions: false,
                              validator: (v) =>
                                  valid((v ?? '').trim(), optional: true)
                                      ? null
                                      : 'Enter a valid HTTP(S) URL.',
                              decoration: const InputDecoration(
                                labelText: 'Referer (optional)',
                              ),
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: lines[i].origin,
                              enabled: !saving,
                              keyboardType: TextInputType.url,
                              autocorrect: false,
                              enableSuggestions: false,
                              validator: (v) =>
                                  valid((v ?? '').trim(), optional: true)
                                      ? null
                                      : 'Enter a valid HTTP(S) URL.',
                              decoration: const InputDecoration(
                                labelText: 'Origin (optional)',
                              ),
                            ),
                            const SizedBox(height: 12),
                            PlaybackKeyField(
                              controller: lines[i].keyId,
                              label: 'ClearKey ID (optional)',
                              enabled: !saving,
                              validator: (v) =>
                                  (v ?? '').trim().isEmpty !=
                                          lines[i].keyData.text.trim().isEmpty
                                      ? 'Enter both ClearKey ID and value, or neither.'
                                      : null,
                            ),
                            const SizedBox(height: 12),
                            PlaybackKeyField(
                              controller: lines[i].keyData,
                              label: 'ClearKey value (optional)',
                              enabled: !saving,
                              validator: (v) =>
                                  (v ?? '').trim().isEmpty !=
                                          lines[i].keyId.text.trim().isEmpty
                                      ? 'Enter both ClearKey ID and value, or neither.'
                                      : null,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ExpansionTile(
                    key: ValueKey('channel-line-management-$_manageLines'),
                    initiallyExpanded: _manageLines,
                    onExpansionChanged: (expanded) => _manageLines = expanded,
                    title: const Text('Manage lines'),
                    children: [
                        for (var i = 0; i < lines.length; i++)
                        ListTile(
                            key: ObjectKey(lines[i]),
                          title: TextFormField(
                              controller: lines[i].label,
                            enabled: !saving,
                            validator: (v) => (v ?? '').trim().isEmpty
                                ? 'Enter a line label.'
                                : null,
                            decoration: const InputDecoration(
                                labelText: 'Line label *',
                              ),
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Move line up',
                                  onPressed: saving || i == 0
                                      ? null
                                      : () => moveLine(i, -1),
                                  icon: const Icon(
                                    Icons.arrow_upward,
                                    size: 18,
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Move line down',
                                  onPressed: saving || i == lines.length - 1
                                      ? null
                                      : () => moveLine(i, 1),
                                  icon: const Icon(
                                    Icons.arrow_downward,
                                    size: 18,
                                  ),
                          ),
                                IconButton(
                            tooltip: 'Remove line',
                                  onPressed: saving || lines.length == 1
                                      ? null
                                      : () => removeLine(lines[i]),
                            icon: const Icon(Icons.delete_outline),
                          ),
                              ],
                            ),
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                      TextButton.icon(
                              onPressed: saving || lines.length >= 100
                                  ? null
                                  : addLine,
                        icon: const Icon(Icons.add),
                        label: const Text('Add line'),
                      ),
                            TextButton.icon(
                              onPressed: saving || lines.length >= 100
                                  ? null
                                  : bulkImport,
                              icon: const Icon(Icons.playlist_add),
                              label: const Text('Bulk add lines'),
                            ),
                    ],
                  ),
                ],
                    ),
                  ],
                ),
              ),
            ),
    ),
  );
}
