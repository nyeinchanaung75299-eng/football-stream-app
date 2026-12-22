import 'highlight_matches_page.dart'; import '../services/error_logging.dart';
import '../widgets/admin_feedback.dart'; import '../widgets/secret_text.dart';
import 'dart:async'; import 'package:flutter/material.dart';
import 'package:flutter/services.dart'; import 'package:intl/intl.dart';
import '../services/highlights_service.dart';
import 'package:url_launcher/url_launcher.dart';

/// Session-scoped, lazy direct-link catalogue. No media is downloaded until
/// the Admin requests extracted links or an explicit first-byte link recheck.
class HighlightsPage extends StatefulWidget {
  const HighlightsPage({super.key, this.service = const HighlightsService()});
  final HighlightsService service;

  @override
  State<HighlightsPage> createState() => _HighlightsPageState();
}

class _HighlightsPageState extends State<HighlightsPage> {
  final _search = TextEditingController();
  Map<String, dynamic>? _data;
  Future<void>? _inFlight;
  DateTime? _loadedAt;
  String? _error;
  bool _opening = false;
  final _scroll = ScrollController();
  Timer? _debounce, _refreshTimer;
  AppLifecycleListener? _lifecycle;
  int _epoch = 0, _nextOffset = 0;
  bool _hasMore = true;
  String _loadedQuery = '';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_loadNearEnd);
    _load();
    _refreshTimer = Timer.periodic(const Duration(minutes: 15), (_) {
      final state = WidgetsBinding.instance.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) {
        // Periodic refresh bypasses the 15-minute cache guard.
        _refreshIfVisible(force: true);
      }
    });
    _lifecycle = AppLifecycleListener(onResume: _refreshIfVisible);
  }

  void _refreshIfVisible({bool force = false}) {
    if (!mounted ||
        _inFlight != null ||
        _opening ||
        (_debounce?.isActive ?? false) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _load(force: force);
    setState(() {});
  }

  @override
  void dispose() {
    _search.dispose();
    _debounce?.cancel();
    _refreshTimer?.cancel();
    _lifecycle?.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _loadNearEnd() {
    if (_scroll.hasClients &&
        _scroll.position.extentAfter < 300 &&
        _hasMore &&
        _inFlight == null &&
        _error == null) _load(more: true);
  }

  bool _pendingForce = false;
  Future<void> _load({bool force = false, bool more = false}) {
    if (_inFlight != null) {
      // A3-6: queue newest query instead of dropping it.
      if (force || !more) _pendingForce = true;
      return _inFlight!;
    }
    if (!force &&
        !more &&
        _loadedQuery == _search.text.trim() &&
        _loadedAt != null &&
        DateTime.now().difference(_loadedAt!) < const Duration(minutes: 15)) {
      return Future.value();
    }
    if (!more) _epoch++;
    final operation = _fetch(
        force, more, more ? _nextOffset : 0, _search.text.trim(), _epoch);
    _inFlight = operation;
    operation.whenComplete(() {
      if (identical(_inFlight, operation)) _inFlight = null;
      if (_pendingForce && mounted) {
        _pendingForce = false;
        unawaited(_load(force: true));
      }
      if (mounted) {
        setState(() {});
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _loadNearEnd();
        });
      }
    });
    return operation;
  }

  Future<void> _fetch(
      bool force, bool more, int offset, String query, int epoch) async {
    try {
      final data = await widget.service.request(
          'catalog', {'force': force, 'offset': offset, 'query': query});
      if (!mounted || epoch != _epoch) return;
      setState(() {
        _error = null;
        if (data['unavailable'] != true || _data == null) {
          final entries = <String, Map<String, dynamic>>{
            if (more)
              for (final row in highlightMaps(_data?['entries']))
                row['id'].toString(): row,
            for (final row in highlightMaps(data['entries']))
              row['id'].toString(): row,
          };
          _data = {...data, 'entries': entries.values.toList()};
          // A2-12: non-advancing offset ends pagination (no loop).
          _nextOffset = (data['next_offset'] as num?)?.toInt() ?? offset;
          _hasMore = data['has_more'] == true && _nextOffset > offset;
          _loadedQuery = query;
        }
        if (data['unavailable'] == true || data['stale'] == true) {
          _error = 'Could not refresh highlights.';
        } else {
          _loadedAt = DateTime.now();
        }
      });
    } catch (error, stack) { logCaughtError('highlights', error, stack);
      if (mounted && epoch == _epoch)
        setState(() => _error = 'Could not refresh highlights.');
    }
  }

  void _notice(String message) {
    if (mounted)
      (ScaffoldMessenger.of(context)..hideCurrentSnackBar())
          .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _copy(String value, {bool secret = false}) async {
    if (secret && !await confirmSecretCopy(context)) return;
    try {
      await Clipboard.setData(ClipboardData(text: value));
      _notice('Copied.');
    } catch (error, stack) { logCaughtError('highlights', error, stack);
      _notice('Copy failed. Select and copy the URL shown in the details.');
    }
  }


  /// DasFootball publishes no direct MP4/HLS for Extended HL (members
  /// endpoint, Gold-only download) or Full Match (Gold sign-in only), so
  /// those variants cannot be imported as lines. The source page opens on
  /// the Extended HL tab by default; Full Match sign-in happens there.
  Uri? _dasMatchPage(Map<String, dynamic> entry) {
    final uri = Uri.tryParse(entry['source_page_url']?.toString() ?? '');
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'dasfootball.com' ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        !uri.path.startsWith('/match/')) return null;
    return uri;
  }

  Future<void> _openSourcePage(Uri uri) async {
    try {
      final opened = await launchUrl(uri,
          mode: LaunchMode.externalApplication, webOnlyWindowName: '_blank');
      if (!opened) _notice('Could not open the DasFootball page.');
    } catch (error, stack) { logCaughtError('highlights', error, stack);
      _notice('Could not open the DasFootball page.');
    }
  }

  Widget? _extendedFullFallback(Map<String, dynamic> entry) {
    final extended = entry['extended_available'] == true;
    final full = entry['full_available'] == true;
    final uri = _dasMatchPage(entry);
    if ((!extended && !full) || uri == null) return null;
    final note = extended && full
        ? 'Extended HL and Full Match have no direct link to import. '
            'Extended HL plays on DasFootball; Full Match needs '
            'DasFootball Gold sign-in there.'
        : extended
            ? 'Extended HL has no direct link to import. '
                'It plays on DasFootball.'
            : 'Full Match has no direct link to import. '
                'It needs DasFootball Gold sign-in on DasFootball.';
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(note, style: const TextStyle(fontSize: 12)),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          icon: const Icon(Icons.open_in_new, size: 18),
          onPressed: () => _openSourcePage(uri),
          label: Text(extended
              ? 'Open DasFootball page (Extended HL)'
              : 'Open DasFootball page (Full Match)'),
        ),
      ]),
    );
  }

  Future<void> _details(Map<String, dynamic> row) async {
    if (_opening) return;
    setState(() => _opening = true);
    Map<String, dynamic> entry;
    try {
      final result =
          await widget.service.request('details', {'entry_id': row['id']});
      entry = Map<String, dynamic>.from(result['entry'] as Map);
    } catch (error, stack) { logCaughtError('highlights', error, stack);
      _notice('Could not extract links. Please retry.');
      return;
    } finally {
      if (mounted) setState(() => _opening = false);
    }
    if (!mounted) return;
    final lines = highlightMaps(entry['lines']);
    setState(() {
      final entries = highlightMaps(_data?['entries']);
      _data = {
        ...?_data,
        'entries': [
          for (final item in entries) item['id'] == entry['id'] ? entry : item
        ]
      };
    });
    if (entry['source_page_only'] == true) {
      final sourcePage = entry['source_page_url']?.toString() ?? '';
      final uri = _dasMatchPage(entry);
      if (uri == null) {
        _notice('Normal highlights page could not be verified.');
        return;
      }
      await showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (sheet) => Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(entry['title']?.toString() ?? 'Highlights',
                  style: Theme.of(sheet).textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text('Normal highlights · publisher page'),
              const SizedBox(height: 8),
              const Text(
                  'No verified direct video link. Watch on the original source page.'),
              if (_extendedFullFallback(entry) != null)
                _extendedFullFallback(entry)!,
              const SizedBox(height: 8),
              SelectableText(sourcePage),
              const SizedBox(height: 12),
              FilledButton.icon(
                icon: const Icon(Icons.open_in_new),
                onPressed: () => _openSourcePage(uri),
                label: const Text('Open DasFootball page'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.copy),
                onPressed: () {
                  Navigator.pop(sheet);
                  _copy(sourcePage);
                },
                label: const Text('Copy source page URL'),
              ),
            ],
          ),
        ),
      );
      return;
    }
    if (lines.isEmpty) {
      _notice(
          'No working direct link was returned by this source. Refresh later to try again.');
      return;
    }
    final checks = <String, String>{};
    final checking = <String>{};
    final adding = <String>{}, added = <String>{};
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (sheet) => StatefulBuilder(
          builder: (_, update) => ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(sheet).height * .85),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Select Stream Quality',
                            style: Theme.of(sheet).textTheme.titleLarge),
                        Text(entry['title']?.toString() ?? 'Highlights',
                            style: Theme.of(sheet).textTheme.titleLarge),
                        const SizedBox(height: 8),
                        Text('${lines.length} extracted links • DasFootball'),
                        const Text(
                            'Add saves to Highlights. Video playback is not verified.',
                            style: TextStyle(fontSize: 12)),
                        if (_extendedFullFallback(entry) != null)
                          _extendedFullFallback(entry)!,
                        for (final line in lines)
                          Card(
                            margin: const EdgeInsets.only(top: 12),
                            child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(children: [
                                        Expanded(
                                            child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                              Text(
                                                  '${line['label']} • ${line['stream_type'].toString().toUpperCase()}',
                                                  style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.bold)),
                                              const SizedBox(height: 6),
                                              SecretText(
                                                  label: 'URL',
                                                  value: line['stream_url']
                                                      .toString()),
                                              for (final field in [
                                                'referer',
                                                'origin',
                                                'user_agent'
                                              ])
                                                if (line[field] != null)
                                                  SecretText(
                                                      label: field,
                                                      value: line[field]
                                                          .toString()),
                                              const SizedBox(height: 8),
                                              Text(
                                                  checks[line['id']] ??
                                                      (line['link_check'] is Map
                                                          ? 'Link reachable • HTTP ${(line['link_check'] as Map)['http']}'
                                                          : 'Link not checked'),
                                                  style: const TextStyle(
                                                      fontSize: 12)),
                                            ])),
                                        IconButton(
                                            tooltip: 'Copy URL',
                                            icon:
                                                const Icon(Icons.copy_rounded),
                                            onPressed: () => _copy(
                                                line['stream_url'].toString())),
                                        FilledButton(
                                            onPressed: adding
                                                    .contains(line['id'])
                                                ? null
                                                : () async {
                                                    final id =
                                                        line['id'].toString();
                                                    update(
                                                        () => adding.add(id));
                                                    try {
                                                      final destinations =
                                                          await widget.service
                                                              .destinations();
                                                      if (!sheet.mounted)
                                                        return;
                                                      final matchId =
                                                          await chooseHighlightMatch(
                                                              sheet,
                                                              destinations);
                                                      if (matchId == null ||
                                                          !sheet.mounted)
                                                        return;
                                                      if (matchId.isEmpty) {
                                                        await widget.service
                                                            .save(entry, line);
                                                      } else {
                                                        await widget.service
                                                            .save(
                                                                entry, line,
                                                                matchId:
                                                                    matchId);
                                                      }
                                                      if (sheet.mounted)
                                                        update(() =>
                                                            added.add(id));
                                                      _notice(
                                                          'Added to Highlights.');
                                                    } catch (error, stack) { logCaughtError('highlights', error, stack);
                                                      _notice(
                                                          'Could not add highlight. Please retry.');
                                                    } finally {
                                                      if (sheet.mounted)
                                                        update(() =>
                                                            adding.remove(id));
                                                    }
                                                  },
                                            child:
                                                Text(adding.contains(line['id'])
                                                    ? 'Adding…'
                                                    : added.contains(line['id'])
                                                        ? 'Added ✓'
                                                        : 'Add')),
                                      ]),
                                      Wrap(spacing: 6, children: [
                                        TextButton.icon(
                                            icon: const Icon(
                                                Icons.content_paste,
                                                size: 18),
                                            label: const Text('Copy details'),
                                            onPressed: () => _copy(
                                                highlightCopyDetails(line), secret: true)),
                                        TextButton.icon(
                                            icon: const Icon(
                                                Icons.fact_check_outlined,
                                                size: 18),
                                            label: Text(
                                                checking.contains(line['id'])
                                                    ? 'Checking…'
                                                    : 'Check link'),
                                            onPressed: checking
                                                    .contains(line['id'])
                                                ? null
                                                : () async {
                                                    final id =
                                                        line['id'].toString();
                                                    update(
                                                        () => checking.add(id));
                                                    try {
                                                      final response =
                                                          await widget.service
                                                              .request(
                                                                  'check', {
                                                        'entry_id': entry['id'],
                                                        'line_id': id
                                                      });
                                                      final check =
                                                          response['check']
                                                              as Map;
                                                      if (sheet.mounted)
                                                        update(() => checks[
                                                                id] =
                                                            '${check['status'] == 'reachable' ? 'Link reachable' : 'Failed / invalid link'} • HTTP ${check['http']} • ${check['ms']} ms');
                                                    } catch (error, stack) { logCaughtError('highlights', error, stack);
                                                      if (sheet.mounted)
                                                        update(() => checks[
                                                                id] =
                                                            'Check failed. Refresh the list if this link changed.');
                                                    } finally {
                                                      if (sheet.mounted)
                                                        update(() => checking
                                                            .remove(id));
                                                    }
                                                  }),
                                      ]),
                                    ])),
                          ),
                        if (lines.isEmpty)
                          const Padding(
                              padding: EdgeInsets.symmetric(vertical: 16),
                              child: Text(
                                  'No direct HLS / MP4 link was extracted. Refresh the list.')),
                      ]),
                ),
              )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loading = _inFlight != null;
    final dateFormat = DateFormat('dd MMM, h:mm a');
    final now = DateTime.now().toUtc();
    const myanmarOffset = Duration(hours: 6, minutes: 30);
    final myanmarNow = now.add(myanmarOffset);
    final earliest =
        DateTime.utc(myanmarNow.year, myanmarNow.month, myanmarNow.day - 2);
    final dayFormat = DateFormat('yyyy-MM-dd');
    final firstDay = dayFormat.format(earliest);
    final today = dayFormat.format(myanmarNow);
    final rows = highlightMaps(_data?['entries']).where((row) {
      if (!highlightMatchesQuery(row, _search.text)) return false;
      if (_data?['window_days'] != 3) return true;
      final published =
          DateTime.tryParse(row['published_at']?.toString() ?? '');
      final day = published == null
          ? row['match_date']?.toString() ?? ''
          : dayFormat.format(published.toUtc().add(myanmarOffset));
      return day.compareTo(firstDay) >= 0 && day.compareTo(today) <= 0;
    }).toList();
    final info = [
      for (final (key, label) in [
        ('latest_published_at', 'Latest published'),
        ('updated_at', 'Last refreshed'),
      ])
        if (DateTime.tryParse(_data?[key]?.toString() ?? '') case final time?)
          '$label: ${dateFormat.format(time.toUtc().add(myanmarOffset))} MMT',
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Highlights'), actions: [
        IconButton(
            tooltip: 'Saved highlights',
            icon: const Icon(Icons.video_library_outlined),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                builder: (_) => SavedHighlightsPage(service: widget.service)))),
        IconButton(
            tooltip: 'Refresh highlights',
            onPressed: loading
                ? null
                : () {
                    _load(force: true);
                    setState(() {});
                  },
            icon: const Icon(Icons.refresh)),
      ]),
      body: AdminMaxWidth(child: Column(children: [
        Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
            child: TextField(
                controller: _search,
                onChanged: (_) {
                  setState(() {
                    _hasMore = false;
                    _epoch++;
                  });
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 350),
                      () => _load(force: true));
                },
                decoration: InputDecoration(
                    hintText: 'Search teams or highlights',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close),
                            onPressed: () {
                              setState(() => _search.clear());
                              _load(force: true);
                            })))),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(children: [
            Expanded(
                child: Text('DasFootball · ${rows.length} highlights',
                    style: const TextStyle(fontSize: 12))),
            if (info.isNotEmpty)
              IconButton(
                icon: const Icon(Icons.info_outline, size: 18),
                tooltip: 'Highlight source details',
                visualDensity: VisualDensity.compact,
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (dialog) => AlertDialog(
                    title: const Text('DasFootball'),
                    content: Text(info.join('\n')),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialog),
                        child: const Text('Close'),
                      )
                    ],
                  ),
                ),
              ),
          ]),
        ),
        if (loading || _opening) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(children: [
              Expanded(
                  child: Text(_error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error))),
              TextButton(
                onPressed: loading ? null : () => _load(force: true),
                child: const Text('Retry'),
              ),
            ]),
          ),
        Expanded(
            child: RefreshIndicator(
                onRefresh: () => _load(force: true),
                child: ListView.builder(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  key: const PageStorageKey('highlights-dasfootball'),
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 20),
                  itemCount:
                      rows.isEmpty ? 1 : rows.length + (_hasMore ? 1 : 0),
                  itemBuilder: (context, index) {
                    if (rows.isEmpty)
                      return Padding(
                          padding: const EdgeInsets.all(20),
                          child: Text(loading
                              ? 'Extracting highlight links…'
                              : 'No extracted links to show. Refresh or clear your search.'));
                    if (index >= rows.length)
                      return TextButton(
                          onPressed: loading ? null : () => _load(more: true),
                          child: Text(loading
                              ? 'Loading more…'
                              : 'Load more highlights'));
                    final row = rows[index];
                    final count = highlightMaps(row['lines']).length;
                    final published =
                        DateTime.tryParse(row['published_at']?.toString() ?? '')
                            ?.toUtc()
                            .add(myanmarOffset);
                    final lineLabel = count == 0
                        ? 'Get links'
                        : '$count ${count == 1 ? 'link' : 'links'}';
                    final date = published == null
                        ? row['match_date']?.toString()
                        : dateFormat.format(published);
                    return Card(
                        child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                                vertical: 6, horizontal: 12),
                            leading: row['thumbnail_url'] == null
                                ? const Icon(Icons.link)
                                : ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.network(
                                        row['thumbnail_url'].toString(),
                                        cacheWidth: 128,
                                        width: 64,
                                        height: 48,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) =>
                                            const SizedBox(
                                                width: 64,
                                                height: 48,
                                                child: Icon(Icons.link)))),
                            title: Text(
                                row['title']?.toString() ?? 'Highlights',
                                maxLines: 3),
                            subtitle: Text(
                                [
                                  lineLabel,
                                  if (date != null && date.isNotEmpty) date,
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: _opening ? null : () => _details(row)));
                  },
                ))),
      ])),
    );
  }
}

class SavedHighlightsPage extends StatefulWidget {
  const SavedHighlightsPage({super.key, required this.service});
  final HighlightsService service;
  @override
  State<SavedHighlightsPage> createState() => _SavedHighlightsPageState();
}

class _SavedHighlightsPageState extends State<SavedHighlightsPage> {
  final items = <Map<String, dynamic>>[];
  String? deleting, error;
  bool loading = false, hasMore = true;
  int _nextOffset = 0; // A2-12
  int pageSize = 50;
  int _visibleSaved = 50;
  @override
  void initState() {
    super.initState();
    reload();
  }

  Future<void> reload({bool more = false}) async {
    if (loading) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final offset = more ? _nextOffset : 0;
      final next = await widget.service.saved(offset: offset, limit: pageSize);
      if (!mounted) return;
      setState(() {
        if (!more) items.clear();
        final ids = items.map((r) => r['id']).toSet();
        final before = items.length;
        items.addAll(next.where((r) => ids.add(r['id'])));
        _nextOffset = offset + next.length;
        hasMore = next.length == pageSize && items.length > before; // A2-12
      });
    } catch (loadError) {
      debugPrint('[highlights] load highlights failed: $loadError');
      if (mounted) setState(() => error = 'Could not load. Retry');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> remove(Map<String, dynamic> row) async {
    final yes = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
                title: const Text('Delete highlight?'),
                content: Text(row['title']?.toString() ?? 'Highlight'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      style: destructiveFilledStyle(dialog),
                      child: const Text('Delete'))
                ]));
    if (yes != true || !mounted) return;
    setState(() => deleting = row['id'].toString());
    try {
      // Snapshot first so Undo can restore the exact row (Admin-28).
      final saved = await widget.service.snapshot(row['id'].toString());
      await widget.service.remove(row['id'].toString());
      if (mounted) {
        reload();
        showAdminMessage(
          context,
          'Highlight deleted.',
          actionLabel: saved == null ? null : 'Undo',
          onAction: () async {
            try {
              await widget.service.restore(saved!);
              if (mounted) {
                showAdminMessage(context, 'Restored.');
                reload();
              }
            } catch (error) {
              if (mounted) {
                showAdminError(
                    context, 'Could not restore. Add it again manually.', error);
              }
            }
          },
        );
      }
    } catch (error, stack) { logCaughtError('highlights', error, stack);
      if (mounted)
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
            const SnackBar(content: Text('Delete failed. Refresh and retry.')));
    } finally {
      if (mounted) setState(() => deleting = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Saved highlights'), actions: [
        IconButton(
            tooltip: 'Refresh saved highlights',
            onPressed: loading ? null : reload, icon: const Icon(Icons.refresh))
      ]),
      body: AdminMaxWidth(child: RefreshIndicator(
          onRefresh: reload,
          child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                if (loading) const LinearProgressIndicator(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Row(children: [
                    Expanded(
                        child: Semantics(
                            liveRegion: true,
                            child: Text('${items.length} saved highlights',
                                style: const TextStyle(fontSize: 12)))),
                    const Text('Load', style: TextStyle(fontSize: 12)),
                    const SizedBox(width: 6),
                    DropdownButton<int>(
                      value: pageSize,
                      underline: const SizedBox.shrink(),
                      isDense: true,
                      items: const [
                        DropdownMenuItem(value: 25, child: Text('25/page')),
                        DropdownMenuItem(value: 50, child: Text('50/page')),
                        DropdownMenuItem(value: 100, child: Text('100/page')),
                      ],
                      onChanged: loading
                          ? null
                          : (value) {
                              if (value == null) return;
                              setState(() => pageSize = value);
                              reload();
                            },
                    ),
                  ]),
                ),
                if (error != null && items.isEmpty)
                  AdminErrorPanel(
                      message:
                          'Could not load saved highlights. Check your connection and retry.',
                      onRetry: () => reload(),
                      retryLabel: 'Retry loading highlights')
                else if (error != null)
                  ListTile(
                    leading: Icon(Icons.cloud_off_outlined,
                        color: Theme.of(context).colorScheme.error),
                    title: const Text(
                        'Refresh failed. Showing the highlights already loaded.'),
                    trailing: TextButton(
                        onPressed: loading
                            ? null
                            : () => reload(more: items.isNotEmpty),
                        child: const Text('Retry')),
                  ),
                if (!loading && items.isEmpty && error == null)
                  const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                          'No saved highlights. Use Add on a source link.')),
                for (final row in items.take(_visibleSaved))
                  ListTile(
                      title: Text(row['title']?.toString() ?? 'Highlight'),
                      subtitle: Text(maskedUrlLabel(row['video_url']),
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      trailing: IconButton(
                          tooltip: 'Delete highlight',
                          onPressed: deleting == null && !loading
                              ? () => remove(row)
                              : null,
                          icon: const Icon(Icons.delete_outline))),
                if (items.length > _visibleSaved)
                  OutlinedButton(
                      onPressed: () => setState(() => _visibleSaved += 50),
                      child: Text('Show more loaded (${_visibleSaved} of ${items.length})')),
                if (hasMore && items.isNotEmpty)
                  OutlinedButton(
                      onPressed: loading ? null : () => reload(more: true),
                      child: const Text('Load more highlights')),
              ]))));
}
