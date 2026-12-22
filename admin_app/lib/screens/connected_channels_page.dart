import '../services/line_share_payload.dart';
import '../services/error_logging.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/channel_source_service.dart';
import '../services/connected_channel_source.dart';
import '../widgets/match_destination_sheet.dart';
import '../connected_channel_providers.dart';
import '../widgets/admin_feedback.dart';
import '../widgets/secret_text.dart';
import '../services/stream_preview_diagnostics.dart';

class ConnectedChannelsPage extends StatefulWidget {
  const ConnectedChannelsPage({super.key, this.sportsOnly = false});
  final bool sportsOnly;
  @override
  State<ConnectedChannelsPage> createState() => _ConnectedChannelsPageState();
}

class _ConnectedChannelsPageState extends State<ConnectedChannelsPage> {
  late final service = ConnectedChannelSource(source: widget.sportsOnly ? 'livetv' : 'darkbyte');
  final search = TextEditingController();
  Timer? _debounce;
  int page = 0;
  int pageSize = 100;
  static const _backendPageSize = 100;
  String sourceFilter = '0';
  Future<Map<String, String>>? _githubSources;
  bool _githubSourcesFailed = false;
  Future<Map<String, String>> get githubSources =>
      widget.sportsOnly
          ? Future.value(const {})
          : _githubSources ??= _loadGithubSources();

  Future<Map<String, String>> _loadGithubSources() async {
    try {
      final result = await service.request('github_sources');
      return {
        for (final row in (result['entries'] as List? ?? []).whereType<Map>())
          if (row['enabled'] == true && row['repository'] is String)
            row['repository'] as String:
              (row['display_name'] ?? row['repository']).toString(),
      };
    } catch (error, stack) {
      logCaughtError('connected channels page', error, stack);
      _githubSourcesFailed = true;
      return const {};
    }
  }

  String kind = '';
  bool working = false;
  late Future<Map<String, dynamic>> catalog = load();
  Future<Map<String, dynamic>> load() => service.request('catalog', {
    if (sourceFilter.startsWith('repo:'))
      'github_repository': sourceFilter.substring(5)
    else
      'provider': int.parse(sourceFilter),
    'kind': kind, 'query': search.text.trim(),
    'page': AdminSubPaging.backendPage(page, pageSize, _backendPageSize),
  });
  void refresh({bool resetPage = false}) {
    if (resetPage) page = 0;
    setState(() { catalog = load(); });
  }
  @override
  void dispose() { _debounce?.cancel(); search.dispose(); super.dispose(); }
  void notice(String text) {
    if (mounted) (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(SnackBar(content: Text(text)));
  }
  Future<void> mutate(String action, Map<String, dynamic> fields) async {
    // A2-28: lock before the dialog so double-taps can't stack dialogs.
    if (working) return;
    setState(() => working = true);
    if (const {'sync', 'settings', 'unlink', 'pause'}.contains(action)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(action == 'sync'
              ? 'Sync connected channels?'
              : action == 'unlink'
                  ? 'Disconnect this channel?'
                  : 'Change auto-sync?'),
          content: Text(action == 'unlink'
              ? 'The saved channel is kept; it will no longer follow source updates.'
              : 'This updates connected channel entries on the server.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Confirm')),
          ],
        ),
      );
      if (ok != true || !mounted) {
        if (mounted) setState(() => working = false);
        return;
      }
    }
    try {
      await service.request(action, fields);
      if (mounted) refresh();
      if (action == 'sync') notice('Source checked. Connected channels updated.');
    } catch (error) { notice(error is StateError ? error.message.toString() : 'Could not complete the request. Refresh before retrying.'); }
    finally { if (mounted) setState(() => working = false); }
  }
  Future<void> add(Map<String, dynamic> row, {String? channelId}) async {
    await mutate('import', {'entry_id': row['id'], if (channelId != null) 'channel_id': channelId});
  }
  bool _choosing = false;
  Future<void> chooseExisting(Map<String, dynamic> row) async {
    if (_choosing || working) return;
    _choosing = true;
    try {
      final channels = await ChannelSourceService(Supabase.instance.client).list();
      if (!mounted) return;
      var query = '';
      final sheetSearch = TextEditingController();
      final selected = await showModalBottomSheet<String>(context: context,
        isScrollControlled: true, showDragHandle: true, useSafeArea: true,
        builder: (sheet) => StatefulBuilder(builder: (_, update) => SizedBox(
          height: MediaQuery.sizeOf(sheet).height * .7,
          child: Column(children: [
            const Padding(padding: EdgeInsets.all(12), child: Text('Add line to existing channel')),
            Padding(padding: const EdgeInsets.symmetric(horizontal: 14), child: TextField(
              controller: sheetSearch,
              autocorrect: false, enableSuggestions: false,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(hintText: 'Search channels', prefixIcon: const Icon(Icons.search),
                suffixIcon: query.isEmpty ? null : IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close),
                  onPressed: () => update(() { sheetSearch.clear(); query = ''; }))),
              onChanged: (value) => update(() => query = value),
            )),
            Builder(builder: (_) {
              final shown = channels.where((item) => channelMatchesSearch(item, query)).toList();
              return Padding(padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
                child: Align(alignment: Alignment.centerLeft,
                  child: Semantics(liveRegion: true,
                    child: Text('${shown.length} of ${channels.length} channels', style: const TextStyle(fontSize: 12)))));
            }),
            Expanded(child: Builder(builder: (_) {
              final shown = channels.where((item) => channelMatchesSearch(item, query)).toList();
              if (shown.isEmpty) {
                return Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text('No matching channels.'),
                  if (query.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: () => update(() { sheetSearch.clear(); query = ''; }),
                      child: const Text('Clear search')),
                  ],
                ]));
              }
              return ListView.builder(
                itemCount: shown.length,
                itemBuilder: (_, index) {
                  final channel = shown[index];
                  return ListTile(
                      title: Text(channel['name']?.toString() ?? 'Channel'),
                      subtitle: Text(channel['category']?.toString() ?? ''),
                      onTap: () =>
                          Navigator.pop(sheet, channel['id'].toString()));
                },
              );
            })),
          ]),
        )),
      );
      sheetSearch.dispose();
      if (selected != null && mounted) await add(row, channelId: selected);
    } catch (error, stack) {
      logCaughtError('connected channels page', error, stack); notice('Could not load existing channels.'); }
    finally { _choosing = false; }
  }
  Future<void> addToMatch(Map<String, dynamic> row, Map line) async {
    if (working) return;
    try {
      final rows = await Supabase.instance.client.from('matches')
          .select('id,home_team,away_team,league,kickoff_at')
          .eq('is_active', true).eq('is_finished', false).eq('publish_state', 'published').isFilter('deleted_at', null)
          .gte('kickoff_at', DateTime.now().toUtc().subtract(const Duration(hours: 12)).toIso8601String())
          .order('kickoff_at').limit(300).timeout(const Duration(seconds: 15));
      if (!mounted) return;
      if (rows.isEmpty) { notice('No active NCA matches. Add a match in Live Management first.'); return; }
      final matchId = await showModalBottomSheet<String>(context: context,
        showDragHandle: true, isScrollControlled: true, useSafeArea: true,
        builder: (_) => MatchDestinationSheet(matches: List<Map<String, dynamic>>.from(rows)),
      );
      if (matchId == null || !mounted) return;
      setState(() => working = true);
      try {
        final result = await service.request('add_match', {
          'entry_id': row['id'], 'source_line_id': line['id'], 'match_id': matchId,
        });
        notice(result['already_exists'] == true ? 'This line is already on the match.' : 'Added to match. Source updates are enabled.');
      } finally { if (mounted) setState(() => working = false); }
    } catch (error) {
      notice(error is StateError ? error.message.toString() : 'Could not add this source line to the match.');
    }
  }
  final _openingDetails = <Object?>{};
  Future<void> details(Map<String, dynamic> row) async {
    if (!_openingDetails.add(row['id'])) return;
    try {
      final response = await service.request('details', {'entry_id': row['id']});
      if (!mounted) return;
      if (response['entry'] is! Map) {
        notice('Could not load channel details.');
        return;
      }
      final entry = Map<String, dynamic>.from(response['entry'] as Map);
      final lines = (entry['streams'] as List? ?? []).whereType<Map>().toList();
      final meta = entry['event_meta'] as Map?;
      final notes = (meta?['source_line_notes'] as List? ?? const []).whereType<Map>().toList();
      await showModalBottomSheet<void>(context: context, showDragHandle: true,
        isScrollControlled: true, useSafeArea: true,
        builder: (sheet) => SingleChildScrollView(child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 22),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(row['name'].toString(), style: Theme.of(sheet).textTheme.titleLarge),
            const SizedBox(height: 10),
            for (final line in lines) ListTile(contentPadding: EdgeInsets.zero,
              title: Text(line['label']?.toString() ?? 'Line'),
              subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(line['stream_type']?.toString().toUpperCase() ?? 'AUTO'),
                for (final field in const {'key_id': 'Key ID', 'key_data': 'Key Data'}.entries)
                  if (line[field.key]?.toString().isNotEmpty == true)
                      Text('${field.value}: saved (hidden)'),
              ]),
              trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                if (lines.length > 1) IconButton(tooltip: 'Add to Match', icon: const Icon(Icons.playlist_add),
                  onPressed: working ? null : () { Navigator.pop(sheet); addToMatch(row, line); }),
                PopupMenuButton<String>(tooltip: 'Copy link or headers',
                icon: const Icon(Icons.copy),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'stream_url', child: Text('Copy video URL')),
                  const PopupMenuItem(value: 'all', child: Text('Copy all line details')),
                  if (line['key_id']?.toString().isNotEmpty == true) const PopupMenuItem(value: 'key_id', child: Text('Copy Key ID')),
                  if (line['key_data']?.toString().isNotEmpty == true) const PopupMenuItem(value: 'key_data', child: Text('Copy Key Data')),
                  if (line['referer'] != null) const PopupMenuItem(value: 'referer', child: Text('Copy Referer')),
                  if (line['origin'] != null) const PopupMenuItem(value: 'origin', child: Text('Copy Origin')),
                ],
                onSelected: (field) async {
                  final secret = field != 'stream_url' || lineHasSecret(line);
                  if (secret && !await confirmSecretCopy(sheet)) return;
                  await Clipboard.setData(ClipboardData(
                      text: field == 'all'
                          ? LineSharePayload.details(line)
                          : line[field]?.toString() ?? ''));
                  if (sheet.mounted) {
                    ScaffoldMessenger.of(sheet).showSnackBar(
                        const SnackBar(content: Text('Copied.')));
                  }
                },
              )]),
            ),
            if (lines.length == 1) FilledButton.tonalIcon(
              icon: const Icon(Icons.playlist_add), label: const Text('Add to Match'),
              onPressed: working ? null : () { Navigator.pop(sheet); addToMatch(row, lines.single); }),
            if (lines.isNotEmpty && row['connection'] == null) ...[
              const SizedBox(height: 8),
              FilledButton.icon(icon: const Icon(Icons.add), label: const Text('Add to My Channels'),
                onPressed: () { Navigator.pop(sheet); add(row); }),
              TextButton(onPressed: () { Navigator.pop(sheet); chooseExisting(row); },
                child: const Text('Add line to existing channel')),
            ],
            if (sourcePlayerPage(entry['playlist_url']?.toString() ?? '') !=
                null)
              OutlinedButton.icon(
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open published playlist'),
                  onPressed: () => launchUrl(
                      sourcePlayerPage(entry['playlist_url'].toString())!,
                      mode: LaunchMode.platformDefault,
                      webOnlyWindowName: '_blank')),
            for (final note in notes)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(note['label'].toString()),
                subtitle: Text(note['reason'].toString()),
                leading: const Icon(Icons.info_outline),
              ),
            if (lines.isNotEmpty && row['connection'] != null)
              const Padding(padding: EdgeInsets.only(top: 8),
                child: Text('Already in My Channels, so Add to My Channels is hidden.')),
            if (lines.isEmpty)
              const Padding(padding: EdgeInsets.only(top: 8),
                child: Text('No playable line resolved yet, so Add to Match / My Channels are unavailable.')),
            if (lines.isEmpty && notes.isEmpty && entry['playlist_url'] == null)
              const Text('This entry has no resolved native video line in the published source.'),
          ]),
        )),
      );
    } catch (error, stack) {
      logCaughtError('connected channels page', error, stack); notice('Could not load source details.'); } finally { _openingDetails.remove(row['id']); }
  }
  Widget entryTile(Map<String, dynamic> row, Map<String, String> sourceNames) {
    final connection = row['connection'] is Map ? Map<String, dynamic>.from(row['connection'] as Map) : <String, dynamic>{};
    final count = (row['stream_count'] as num?)?.toInt() ?? 0;
    final meta = row['event_meta'] as Map?;
    final repository = meta?['source_repository']?.toString();
    final sourceName = sourceNames[repository] ??
        connectedChannelProviderName(row['provider']);
    final unavailable = (meta?['source_line_notes'] as List?)?.length ?? 0;
    final countLabel = unavailable > 0 ? '${count + unavailable} lines · $count available'
        : count > 0 ? '$count lines' : row['kind'] == 'playlist' ? 'Playlist' : 'Unresolved';
    final linked = connection.isNotEmpty;
    return ListTile(dense: true,
      title: Text(row['name']?.toString() ?? 'Channel', maxLines: 2),
      subtitle: Text('$sourceName • ${row['category']} • '
        '${linked ? connection['source_missing'] == true ? 'Source missing' : connection['follow_updates'] == true ? 'Following' : 'Paused' : countLabel}'
        '${widget.sportsOnly ? row['epg_id'] != null ? ' • EPG linked' : ' • No verified EPG' : ''}'),
      onTap: () => details(row),
      trailing: linked ? PopupMenuButton<String>(tooltip: 'Connection settings',
        icon: Icon(connection['follow_updates'] == true ? Icons.sync : Icons.pause_circle_outline),
        onSelected: (value) => mutate(value == 'unlink' ? 'unlink' : 'follow', {
          'entry_id': row['id'], if (value != 'unlink') 'enabled': connection['follow_updates'] != true,
        }),
        itemBuilder: (_) => [
          PopupMenuItem(value: 'follow', child: Text(connection['follow_updates'] == true ? 'Pause updates' : 'Resume updates')),
          const PopupMenuItem(value: 'unlink', child: Text('Disconnect and keep saved channel')),
        ],
      ) : count > 0 ? IconButton(tooltip: 'Add to My Channels', icon: const Icon(Icons.add_circle_outline),
        onPressed: working ? null : () => add(row)) : const Icon(Icons.open_in_new, size: 18),
    );
  }
  @override
  Widget build(BuildContext context) => widget.sportsOnly
      ? _buildCatalog(const {})
      : FutureBuilder<Map<String, String>>(
          future: githubSources,
          builder: (context, snapshot) => _buildCatalog(snapshot.data ?? const {}),
        );

  Widget _buildCatalog(Map<String, String> sourceNames) => Scaffold(
    appBar: AppBar(title: Text(widget.sportsOnly ? 'Live TV Sports' : 'Connected channels', overflow: TextOverflow.ellipsis), actions: [
      TextButton.icon(onPressed: working ? null : () => mutate('sync', const {}),
        icon: working ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.sync, size: 18),
        label: const Text('Sync now')),
    ]),
    body: AdminMaxWidth(child: FutureBuilder<Map<String, dynamic>>(future: catalog, builder: (context, snapshot) {
      if (snapshot.hasError && !snapshot.hasData) return AdminErrorPanel(
        message: 'Could not load connected channels. Check your connection and retry.',
        onRetry: refresh,
        retryLabel: 'Retry loading channels');
      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
      final data = snapshot.data!;
      final state = data['state'] is Map
          ? Map<String, dynamic>.from(data['state'] as Map)
          : <String, dynamic>{};
      final allRows = (data['entries'] as List? ?? const [])
          .whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row))
          .toList();
      final rows = AdminSubPaging.slice(allRows, page, pageSize, _backendPageSize);
      final checked = DateTime.tryParse(state['last_checked_at']?.toString() ?? '')?.toLocal();
      final total = (data['total'] as num?)?.toInt() ?? 0;
      return Column(children: [
        SwitchListTile.adaptive(dense: true, title: const Text('Auto-sync every 5 minutes', style: TextStyle(fontSize: 13)),
          subtitle: Text('${state['status']} • ${checked == null ? 'Not checked yet' : DateFormat('dd MMM, h:mm a').format(checked)}', style: const TextStyle(fontSize: 12)),
          value: state['enabled'] == true, onChanged: working ? null : (value) => mutate('settings', {'enabled': value})),
        if (_githubSourcesFailed)
          const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: Text('Source filter unavailable. Catalog still works.',
                  style: TextStyle(fontSize: 12))),
        if ((state['unavailable_repositories'] as List? ?? []).isNotEmpty)
          Padding(padding: const EdgeInsets.symmetric(horizontal:12,vertical:4),child:Text(
            state['status'] == 'partial'
                ? 'Partial sync · ${(state['unavailable_repositories'] as List).join(', ')}. Readable files still sync.'
                : 'Sources unavailable: ${(state['unavailable_repositories'] as List).join(', ')}. Saved entries are retained.',
            style:const TextStyle(fontSize:12))),
        if ((state['unavailable_source_files'] as List? ?? []).isNotEmpty)
          Padding(padding: const EdgeInsets.symmetric(horizontal:12,vertical:4),child:Text(
            'Unreadable Darkbyte files: ${(state['unavailable_source_files'] as List).take(3).join(', ')}',
            style:const TextStyle(fontSize:12))),
        if (snapshot.connectionState == ConnectionState.waiting) const LinearProgressIndicator(),
        Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: TextField(controller: search,
          autocorrect: false, enableSuggestions: false, textInputAction: TextInputAction.search,
          decoration: InputDecoration(hintText: 'Search source channels', prefixIcon: const Icon(Icons.search), isDense: true,
            suffixIcon: search.text.isEmpty ? null : IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close),
              onPressed: () { search.clear(); refresh(resetPage: true); })),
          onChanged: (_) { setState(() {}); _debounce?.cancel(); _debounce = Timer(const Duration(milliseconds: 350), () => refresh(resetPage: true)); })),
        Padding(padding: const EdgeInsets.fromLTRB(12, 4, 12, 0), child: Align(alignment: Alignment.centerLeft,
          child: Semantics(liveRegion: true, child: Text('$total ${total == 1 ? 'result' : 'results'} for the current filters', style: const TextStyle(fontSize: 12))))),
        if (!widget.sportsOnly) Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Row(children: [
          Expanded(child: DropdownButton<String>(isExpanded: true, value: sourceFilter,
            items: [
              const DropdownMenuItem(value: '0', child: Text('All providers')),
              for (final source in visibleConnectedChannelProviders.entries)
                DropdownMenuItem(value: '${source.key}', child: Text(source.value)),
              for (final source in sourceNames.entries)
                DropdownMenuItem(
                  value: 'repo:${source.key}',
                  child: Text(source.value, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (value) { sourceFilter = value ?? '0'; refresh(resetPage: true); })),
          const SizedBox(width: 10),
          Expanded(child: DropdownButton<String>(isExpanded: true, value: kind,
            items: const [DropdownMenuItem(value: '', child: Text('All entries')),
              DropdownMenuItem(value: 'channel', child: Text('Channels')),
              DropdownMenuItem(value: 'event', child: Text('Live events')),
              DropdownMenuItem(value: 'video', child: Text('Videos / highlights')),
              DropdownMenuItem(value: 'playlist', child: Text('Playlists'))],
            onChanged: (value) { kind = value ?? ''; refresh(resetPage: true); })),
        ])),
        Expanded(child: RefreshIndicator(onRefresh: () async { refresh(); await catalog; },
          child: rows.isEmpty ? ListView(children: const [Padding(padding: EdgeInsets.all(20), child: Text('No source entries. Try Sync now or clear filters.'))])
            : ListView.separated(itemCount: rows.length, itemBuilder: (_, index) => entryTile(rows[index], sourceNames),
                separatorBuilder: (_, __) => const Divider(height: 1)))),
        AdminPagination(page: page, pageSize: pageSize, total: total, shown: rows.length,
          onPage: (value) {
            final backendChanged = AdminSubPaging.backendPage(value, pageSize, _backendPageSize) !=
                AdminSubPaging.backendPage(page, pageSize, _backendPageSize);
            page = value;
            if (backendChanged) { refresh(); } else { setState(() {}); }
          },
          onPageSize: (value) { page = 0; pageSize = value; refresh(); }),
      ]);
    })),
  );
}
