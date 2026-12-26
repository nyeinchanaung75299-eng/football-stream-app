import 'dart:async';
import '../services/error_logging.dart';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../admin_settings.dart';
import '../analytics_service.dart';
import '../services/match_paging.dart';
import '../services/live2_mpd_import.dart';
import '../services/myanmar_time.dart';
import '../widgets/unsaved_changes_guard.dart';
import '../services/repository_logo.dart';
import '../widgets/resilient_logo.dart';
import '../widgets/admin_feedback.dart';
import 'admin_activity_page.dart';
import 'live_links_page.dart';


import '../services/admin_improvements.dart';

enum _MatchFilter { all, upcoming, live, finished }

_MatchFilter _matchFilter(Map<String, dynamic> match) {
  if (adminMatchIsFinished(match)) return _MatchFilter.finished;
  return match['is_live'] == true ? _MatchFilter.live : _MatchFilter.upcoming;
}

class EditLivePage extends StatefulWidget {
  const EditLivePage({super.key});

  @override
  State<EditLivePage> createState() => _EditLivePageState();
}

class _EditLivePageState extends State<EditLivePage> {
  List<Map<String, dynamic>>? _allRows;
  bool _loading = true;
  bool _refreshing = false;
  Object? _loadError;
  final _search = TextEditingController();
  String _query = '';
  _MatchFilter _filter = _MatchFilter.all;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _load({int? generation}) async {
    final data = await loadAdminMatches(
      Supabase.instance.client,
      columns: 'id,league,home_team,away_team,home_logo_url,away_logo_url,kickoff_at,sort_order,is_live,is_finished,status_short,is_active,is_featured,publish_state,deleted_at,updated_at,stream_links(count)',
        // A3-24: paint first page while later pages load in background.
        onFirstPage: (first) {
        if (mounted &&
            _allRows == null &&
              (generation == null || generation == _reloadGeneration)) {
            setState(() => _allRows = _prepare(first));
          }
      },
    );
    return _prepare(data);
  }

  List<Map<String, dynamic>> _prepare(List<Map<String, dynamic>> data) {
    final rows = List<Map<String, dynamic>>.from(data)
        .where((row) => row['deleted_at'] == null)
        .toList();
    rows.sort((a, b) {
      final byTime = _kickoffOf(a).compareTo(_kickoffOf(b));
      if (byTime != 0) return byTime;
      final aOrder = (a['sort_order'] as num?)?.toInt() ?? 0;
      final bOrder = (b['sort_order'] as num?)?.toInt() ?? 0;
      final byOrder = aOrder.compareTo(bOrder);
      if (byOrder != 0) return byOrder;
      return '${a['home_team'] ?? ''}'.toLowerCase().compareTo(
        '${b['home_team'] ?? ''}'.toLowerCase(),
      );
    });
    return rows;
  }

  /// Keep the stale list visible while refreshing (Admin-21).
  int _reloadGeneration = 0;
  Future<void> _reload() async {
    if (!mounted) return;
    final generation = ++_reloadGeneration;
    setState(() {
      _refreshing = _allRows != null;
      _loading = _allRows == null;
    });
    try {
      final rows = await _load(generation: generation);
      if (mounted && generation == _reloadGeneration) {
        setState(() {
          _allRows = rows;
          _loadError = null;
        });
      }
    } catch (error) {
      if (mounted && generation == _reloadGeneration) {
        setState(() => _loadError = error);
      }
    } finally {
      if (mounted && generation == _reloadGeneration) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  void _message(String value) {
    if (mounted) showAdminMessage(context, value);
  }

  final _deletingMatches = <String>{};

  Future<void> _deleteMatch(Map<String, dynamic> match) async {
    final id = match['id'].toString();
    if (!_deletingMatches.add(id)) return;
    try {
      final copyToHighlights = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Remove match from Live?'),
          content: Text(
            '${_matchSummary(match)}\n\n'
            'Move to Highlights keeps the match details, logos and score. '
            'Both actions remove its live links.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(dialogContext).colorScheme.error,
              ),
              child: const Text('Delete match'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Move to Highlights'),
            ),
          ],
        ),
      );
      if (copyToHighlights == null || !mounted) return;

      final deleted = await Supabase.instance.client
          .rpc(
        copyToHighlights
            ? 'move_live_match_to_highlights'
            : 'permanently_delete_match',
        params: {'p_match_id': id},
          )
          .timeout(const Duration(seconds: 15));
      if (deleted is! Map || deleted['deleted'] != true) {
        throw StateError('Match deletion was not confirmed.');
      }
      unawaited(
        AnalyticsService.capture('match deleted', properties: {'match_id': id}),
      );
      _message(
        copyToHighlights ? 'Match moved to Highlights.' : 'Match deleted.',
      );
      _reload();
    } catch (error, stack) {
      logCaughtError('edit live page', error, stack);
      unawaited(
        AnalyticsService.capture(
          'match delete failed',
          properties: {'match_id': id},
        ),
      );
      _message('Could not delete the match. Refresh and try again.');
    } finally {
      _deletingMatches.remove(id);
    }
  }

  Future<void> _deleteLinks(Map<String, dynamic> match) async {
    final id = match['id'].toString();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete live links?'),
        content: Text(
          '${_matchSummary(match)}\n\n'
          'All live links for this match will be permanently deleted. '
          'The match itself stays.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            child: const Text('Delete links'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      // A3-3: paginate snapshot (PostgREST 1000-row cap) before delete.
      final savedRows = <Map<String, dynamic>>[];
      for (var offset = 0;; offset += 500) {
        final page = await Supabase.instance.client
            .from('stream_links')
            .select(
              'id,match_id,label,resolution,stream_type,stream_url,referer,origin,key_id,key_data,use_webview,webview_url,is_active,sort_order,channel_id,channel_line_id',
            )
            .eq('match_id', id)
            .order('id')
            .range(offset, offset + 499)
            .timeout(const Duration(seconds: 12));
        savedRows.addAll(List<Map<String, dynamic>>.from(page));
        if (page.length < 500) break;
      }
      final deletedRows = await Supabase.instance.client
          .from('stream_links')
          .delete()
          .eq('match_id', id)
          .select('id')
          .timeout(const Duration(seconds: 12));
      // Mismatch (concurrent change): still offer Undo for snapshot rows.
      final mismatch = deletedRows.length != savedRows.length;
      unawaited(
        AnalyticsService.capture(
        'match live links deleted',
        properties: {'match_id': id},
        ),
      );
      if (mounted) {
        showAdminMessage(
          context,
          mismatch
              ? 'Live links deleted (count changed during delete). Undo restores the snapshot.'
              : 'Live links deleted.',
          actionLabel: savedRows.isEmpty ? null : 'Undo',
          onAction: () async {
            try {
              await Supabase.instance.client
                  .from('stream_links')
                  .upsert(savedRows, onConflict: 'id', ignoreDuplicates: true)
                  .timeout(const Duration(seconds: 12));
              _message('Live links restored.');
            } catch (error) {
              if (mounted) {
                showAdminError(
                  context,
                    'Could not restore the links. Add them again manually.',
                  error,
                );
              }
            }
            _reload();
          },
        );
      }
      _reload();
    } catch (error) {
      if (mounted) {
        showAdminError(
          context,
          'Could not delete live links. Refresh and try again.',
          error,
        );
      }
    }
  }

  Future<void> _editMatch(Map<String, dynamic> match) async {
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => _EditMatchPage(match: match)),
    );
    if (saved == true) {
      _message('Match updated.');
      _reload();
    }
  }

  Future<void> _openLinks(String matchId) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) =>
            LiveLinksPage(initialMatchId: matchId, showUploadForm: false),
      ),
    );
    _reload();
  }

  bool _mpdBusy = false;
  String? _mpdMatchId;

  String _mpdSummary(Live2MpdImportResult r, {required bool all}) {
    if (!all && r.added == 0 && r.alreadyExisted == 0 && r.failed == 0) {
      return 'MPD line မတွေ့ပါ';
    }
    return [
      if (all) 'စစ်ပြီး ${r.checked} ပွဲ',
      'MPD ထည့်ပြီး ${r.added} ခု',
      'ရှိပြီး ${r.alreadyExisted} ခု',
      if (all) 'MPD မတွေ့ ${r.noMpdMatches} ပွဲ',
      if (r.failed > 0) 'မရတာ ${r.failed} ခု',
    ].join(' · ');
  }

  Future<void> _importMpd(Map<String, dynamic> match) async {
    if (_mpdBusy) return;
    setState(() {
      _mpdBusy = true;
      _mpdMatchId = match['id'].toString();
    });
    try {
      final result = await Live2MpdImporter().importForMatch(match);
      _message(_mpdSummary(result, all: false));
      _reload();
    } catch (error) {
      if (mounted) {
        showAdminError(context, 'Live2 MPD ထည့်မရပါ။ ပြန်စမ်းပါ။', error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _mpdBusy = false;
          _mpdMatchId = null;
        });
      }
    }
  }

  Future<void> _importAllMpd() async {
    if (_mpdBusy) return;
    final targets = (_allRows ?? const <Map<String, dynamic>>[])
        .where((m) =>
            !adminMatchIsFinished(m) &&
            m['is_active'] != false &&
            (m['publish_state'] ?? 'published') == 'published')
        .toList();
    if (targets.isEmpty) {
      _message('MPD line မတွေ့ပါ');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('အားလုံး MPD ထည့်'),
        content: Text(
          'Live ပွဲ ${targets.length} ပွဲလုံးအတွက် Live2 က MPD line တွေကိုပဲ ထည့်မယ်။ '
          'ရှိပြီးသား line ထပ်မထည့်ဘူး။',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('မလုပ်သေး'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('ထည့်'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _mpdBusy = true;
      _mpdMatchId = null;
    });
    try {
      final result = await Live2MpdImporter().importForMatches(targets);
      _message(_mpdSummary(result, all: true));
      _reload();
    } catch (error) {
      if (mounted) {
        showAdminError(context, 'Live2 MPD ထည့်မရပါ။ ပြန်စမ်းပါ။', error);
      }
    } finally {
      if (mounted) setState(() => _mpdBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Live Edit & Delete'),
          actions: [
            IconButton(
              tooltip: 'Admin activity',
              icon: const Icon(Icons.history),
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(builder: (_) => const AdminActivityPage()),
              ),
            ),
            IconButton(
              tooltip: 'Refresh matches',
              onPressed: _reload,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
    body: AdminMaxWidth(
      child: Builder(
        builder: (context) {
          if (_allRows == null && _loading) {
            return const Center(child: CircularProgressIndicator());
          }
          if (_allRows == null && _loadError != null) {
            return AdminErrorPanel(
              message:
                  'Could not load matches. Check your connection and retry.',
              onRetry: _reload,
              retryLabel: 'Retry loading matches',
            );
          }
          final all = _allRows ?? const <Map<String, dynamic>>[];
          int countFor(_MatchFilter filter) => filter == _MatchFilter.all
              ? all.length
              : all.where((m) => _matchFilter(m) == filter).length;
          final rows = all.where((match) {
            if (_filter != _MatchFilter.all && _matchFilter(match) != _filter)
              return false;
            final text =
                "${match['home_team']} ${match['away_team']} ${match['league']}"
                    .toLowerCase();
            return _query.split(RegExp(r'\s+')).every(text.contains);
          }).toList();
          return Column(
            children: [
            if (_refreshing) const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: TextField(
                controller: _search,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.search,
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
                decoration: InputDecoration(
                  hintText: 'Search teams or leagues',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          onPressed: () => setState(() {
                            _search.clear();
                            _query = '';
                          }),
                          icon: const Icon(Icons.close),
                        ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Row(
                children: [
                  for (final filter in _MatchFilter.values) ...[
                    Expanded(
                      child: ChoiceChip(
                        visualDensity: VisualDensity.compact,
                        labelPadding: EdgeInsets.zero,
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        label: SizedBox(
                          width: double.infinity,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              '${switch (filter) {
                                _MatchFilter.all => 'All',
                                _MatchFilter.upcoming => 'Upcoming',
                                _MatchFilter.live => 'Live',
                                _MatchFilter.finished => 'Finished',
                              }} (${countFor(filter)})',
                            ),
                          ),
                        ),
                        selected: _filter == filter,
                        onSelected: (_) => setState(() => _filter = filter),
                      ),
                    ),
                    if (filter != _MatchFilter.values.last)
                      const SizedBox(width: 6),
                  ],
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        '${rows.length} ${rows.length == 1 ? 'result' : 'results'}',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                  FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                    ),
                    onPressed: _mpdBusy ? null : _importAllMpd,
                    icon: _mpdBusy && _mpdMatchId == null
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.add, size: 18),
                    label: const Text('အားလုံး MPD ထည့်'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _reload,
                child: rows.isEmpty
                    ? ListView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        children: [
                          const SizedBox(height: 80),
                          const Center(child: Text('No matching matches.')),
                          Center(
                            child: TextButton(
                              onPressed: () => setState(() {
                                _search.clear();
                                _query = '';
                                _filter = _MatchFilter.all;
                              }),
                              child: const Text('Clear search and filters'),
                            ),
                          ),
                        ],
                      )
                    : ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 28),
                        itemCount: rows.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final match = rows[index];
                          final id = match['id'].toString();
                          return _LiveEditCard(
                            match: match,
                            onEditMatch: () => _editMatch(match),
                            onDeleteMatch: () => _deleteMatch(match),
                            onEditLinks: () => _openLinks(id),
                            onDeleteLinks: () => _deleteLinks(match),
                            onImportMpd:
                                _mpdBusy ? null : () => _importMpd(match),
                            mpdBusy: _mpdBusy && _mpdMatchId == id,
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
      );
}

class _LiveEditCard extends StatelessWidget {
  const _LiveEditCard({
    required this.match,
    required this.onEditMatch,
    required this.onDeleteMatch,
    required this.onEditLinks,
    required this.onDeleteLinks,
    required this.onImportMpd,
    required this.mpdBusy,
  });

  final Map<String, dynamic> match;
  final VoidCallback onEditMatch;
  final VoidCallback onDeleteMatch;
  final VoidCallback onEditLinks;
  final VoidCallback onDeleteLinks;
  final VoidCallback? onImportMpd;
  final bool mpdBusy;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = _matchFilter(match);
    final counts = match['stream_links'];
    final linkCount = counts is List && counts.isNotEmpty && counts.first is Map
        ? (counts.first as Map)['count']
        : null;
    final home = '${match['home_team'] ?? 'Home'}';
    final away = '${match['away_team'] ?? 'Away'}';

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${match['league'] ?? 'Football'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.primary,
                      fontWeight: FontWeight.w900,
                      fontSize: 12,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Wrap(
              spacing: 6,
              runSpacing: 4,
              alignment: WrapAlignment.end,
              children: [
                _StatusPill(
                  label: switch (status) {
              _MatchFilter.finished => 'FINISHED',
              _MatchFilter.live => 'LIVE',
              _ => 'SCHEDULED',
                  },
                ),
                // #81: flag stale LIVE for manual review; never auto-end it.
                if (isStaleLive(
                  isLive: match['is_live'] == true,
                  isFinished: adminMatchIsFinished(match),
                  kickoff: _kickoffOf(match),
                  now: DateTime.now(),
                ))
                  const _StatusPill(label: 'STALE LIVE?'),
                if ((match['publish_state'] ?? 'published') != 'published')
                  const _StatusPill(label: 'DRAFT'),
              ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: _TeamBlock(
                    name: home,
                    logo: '${match['home_logo_url'] ?? ''}',
                  ),
                ),
                SizedBox(
                  width: 92,
                  // A-15: rebuild on zone change and label the zone, so a
                  // UTC/Device choice never looks like Myanmar time here.
                  child: ValueListenableBuilder<String>(
                    valueListenable: AdminSettings.instance.timeZone,
                    builder: (_, zone, __) {
                      final kickoff = AdminSettings.displayTimeFor(
                          zone, _kickoffOf(match));
                      return Column(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: colors.primaryContainer,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              DateFormat('h:mm a', 'en_US').format(kickoff),
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: colors.onPrimaryContainer,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ),
                          const SizedBox(height: 4),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              DateFormat('dd MMM', 'en_US').format(kickoff) +
                                  AdminSettings.zoneSuffixFor(zone),
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: 12,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                Expanded(
                  child: _TeamBlock(
                    name: away,
                    logo: '${match['away_logo_url'] ?? ''}',
                  ),
                ),
              ],
            ),
            const Divider(height: 17),
            Row(
              children: [
                Expanded(
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                    ),
                    onPressed: onEditMatch,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('Edit match', maxLines: 1),
                    ),
                  ),
                ),
                Expanded(
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                    ),
                    onPressed: onEditLinks,
                    icon: const Icon(Icons.link, size: 18),
                    label: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        linkCount == null
                            ? 'Links'
                            : 'Links (${linkCount.toString()})',
                        maxLines: 1,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                    ),
                    onPressed: onImportMpd,
                    icon: mpdBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.add, size: 18),
                    label: const FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text('MPD', maxLines: 1),
                    ),
                  ),
                ),
                PopupMenuButton<bool>(
                  tooltip: 'Remove match or links',
                  padding: EdgeInsets.zero,
                  onSelected: (match) {
                    if (match) {
                      onDeleteMatch();
                    } else {
                      onDeleteLinks();
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: true, child: Text('Remove match')),
                    PopupMenuItem(
                      value: false,
                      child: Text('Delete all links'),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _TeamBlock extends StatelessWidget {
  const _TeamBlock({required this.name, required this.logo});

  final String name;
  final String logo;

  @override
  Widget build(BuildContext context) => Column(
        children: [
          _TeamLogo(url: logo),
          const SizedBox(height: 5),
          Text(
            name,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
          ),
        ],
      );
}

class _TeamLogo extends StatelessWidget {
  const _TeamLogo({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    final fallback = Icon(
      Icons.shield_outlined,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
      size: 30,
    );
    if (!url.startsWith('http')) {
      return SizedBox(width: 40, height: 40, child: Center(child: fallback));
    }
    return SizedBox(
      width: 40,
      height: 40,
      child: ResilientLogo(
        value: url,
        fallback: Center(child: fallback),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final live = label == 'LIVE';
    final colors = Theme.of(context).colorScheme;
    final color = live ? colors.error : colors.primary;
    return Semantics(
      label: 'Match status: $label',
      child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 12,
          fontWeight: FontWeight.w900,
          letterSpacing: .5,
        ),
      ),
      ),
    );
  }
}

class _EditMatchPage extends StatefulWidget {
  const _EditMatchPage({required this.match});

  final Map<String, dynamic> match;

  @override
  State<_EditMatchPage> createState() => _EditMatchPageState();
}

class _EditMatchPageState extends State<_EditMatchPage> {
  final _formExit = FormExitHandle();
  late final league = TextEditingController(
    text: '${widget.match['league'] ?? ''}',
  );
  late final home = TextEditingController(
    text: '${widget.match['home_team'] ?? ''}',
  );
  late final away = TextEditingController(
    text: '${widget.match['away_team'] ?? ''}',
  );
  late final homeLogo = TextEditingController(
    text: originalRepositoryLogoUrl('${widget.match['home_logo_url'] ?? ''}'),
  );
  late final awayLogo = TextEditingController(
    text: originalRepositoryLogoUrl('${widget.match['away_logo_url'] ?? ''}'),
  );
  late final order = TextEditingController(
    text: '${widget.match['sort_order'] ?? 0}',
  );
  late DateTime kickoff = myanmarTime(_kickoffOf(widget.match));
  late bool live = widget.match['is_live'] == true;
  late bool active = widget.match['is_active'] == true;
  late bool featured = widget.match['is_featured'] != false;
  late bool published =
      (widget.match['publish_state'] ?? 'published') == 'published';
  bool saving = false;
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    for (final field in [league, home, away, homeLogo, awayLogo, order]) {
      field.dispose();
    }
    _formExit.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final value = await showDatePicker(
      context: context,
      initialDate: kickoff,
      firstDate: DateTime.now().subtract(const Duration(days: 3650)),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (value != null && mounted) {
      setState(() {
        kickoff = DateTime(
          value.year,
          value.month,
          value.day,
          kickoff.hour,
          kickoff.minute,
          kickoff.second,
        );
      });
    }
  }

  Future<void> _pickTime() async {
    final value = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(kickoff),
    );
    if (value != null && mounted) {
      setState(() {
        kickoff = DateTime(
          kickoff.year,
          kickoff.month,
          kickoff.day,
          value.hour,
          value.minute,
          kickoff.second,
        );
      });
    }
  }

  Future<void> _save() async {
    if (saving) return;
    if (_form.currentState?.validate() != true) return;
    if (DateTime.tryParse('${widget.match['kickoff_at'] ?? ''}') == null &&
        kickoff == myanmarTime(_kickoffOf(widget.match))) {
      showAdminError(
        context,
          'This match has no valid kickoff time. Pick a date and time first.',
        StateError('invalid kickoff'),
      );
      return;
    }
    if (home.text.trim().toLowerCase() == away.text.trim().toLowerCase()) {
      showAdminError(
        context,
        'Home and away teams must be different.',
        StateError('same team'),
      );
      return;
    }
    setState(() => saving = true);
    try {
      // A2-3: null/unknown stored state must not be rewritten by an
      // unrelated edit. A field is only sent when it held a valid
      // value or the admin actually changed its switch.
      final m = widget.match;
      final payload = <String, dynamic>{
        'league': league.text.trim(),
        'home_team': home.text.trim(),
        'away_team': away.text.trim(),
        'kickoff_at': myanmarWallToUtc(kickoff).toIso8601String(),
        if (m['sort_order'] is num || order.text.trim() != '0')
          'sort_order': int.parse(order.text.trim()),
        if (m['is_featured'] is bool || featured != (m['is_featured'] != false))
          'is_featured': featured,
        if (const {'published', 'draft'}.contains(m['publish_state']) ||
            published != ((m['publish_state'] ?? 'published') == 'published'))
          'publish_state': published ? 'published' : 'draft',
        if (m['is_live'] is bool || live != (m['is_live'] == true))
          'is_live': live,
        if (m['is_active'] is bool || active != (m['is_active'] == true))
          'is_active': active,
      };
      // Logo fields: omit when untouched so URL normalisation cannot
      // rewrite a stored logo the admin never edited.
      if (homeLogo.text !=
          originalRepositoryLogoUrl('${m['home_logo_url'] ?? ''}')) {
        payload['home_logo_url'] = homeLogo.text.trim().isEmpty
            ? null
            : originalRepositoryLogoUrl(homeLogo.text.trim());
      }
      if (awayLogo.text !=
          originalRepositoryLogoUrl('${m['away_logo_url'] ?? ''}')) {
        payload['away_logo_url'] = awayLogo.text.trim().isEmpty
            ? null
            : originalRepositoryLogoUrl(awayLogo.text.trim());
      }
      var update = Supabase.instance.client
          .from('matches')
          .update(payload)
          .eq('id', widget.match['id']);
      // Optimistic concurrency: refuse to overwrite a newer edit (A-19).
      final expectedUpdatedAt = widget.match['updated_at']?.toString();
      if (expectedUpdatedAt != null && expectedUpdatedAt.isNotEmpty) {
        update = update.eq('updated_at', expectedUpdatedAt);
      }
      final saved = await update
          .select('id')
          .timeout(const Duration(seconds: 12));
      if (saved.isEmpty) {
        throw StateError(
          'This match changed on the server. Refresh and edit again.',
        );
      }
      unawaited(
        AnalyticsService.capture(
        'match updated',
        properties: {
          'match_id': widget.match['id'].toString(),
          'featured': featured,
          'published': published,
          'is_live': live,
          'is_active': active,
        },
        ),
      );
      if (mounted) _formExit.savedPop(context, true);
    } catch (error) {
      if (mounted) {
        showAdminError(
          context,
          'Match update failed. Refresh and try again.',
          error,
        );
      }
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget _twoColumns(Widget left, Widget right) => LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 340) {
        return Column(children: [left, const SizedBox(height: 10), right]);
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: left),
              const SizedBox(width: 10),
              Expanded(child: right),
            ],
          );
        },
      );

  @override
  Widget build(BuildContext context) => UnsavedChangesGuard(
      handle: _formExit,
      controllers: [league, home, away, homeLogo, awayLogo, order],
      busy: saving,
      dirty: () =>
          kickoff != myanmarTime(_kickoffOf(widget.match)) ||
          live != (widget.match['is_live'] == true) ||
          active != (widget.match['is_active'] == true) ||
          featured != (widget.match['is_featured'] != false) ||
          published !=
              ((widget.match['publish_state'] ?? 'published') == 'published'),
      child: Scaffold(
        appBar: AppBar(title: const Text('Live Edit')),
      body: AdminMaxWidth(
        child: SafeArea(
          child: Form(
            key: _form,
            child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            child: Column(
              children: [
                TextFormField(
                  controller: league,
                  enabled: !saving,
                  validator: (v) =>
                      (v ?? '').trim().isEmpty ? 'Enter the league.' : null,
                  decoration: const InputDecoration(labelText: 'League *'),
                ),
                const SizedBox(height: 10),
                _twoColumns(
                  TextFormField(
                    controller: home,
                    enabled: !saving,
                    validator: (v) => (v ?? '').trim().isEmpty
                        ? 'Enter the home team.'
                        : null,
                      decoration: const InputDecoration(
                        labelText: 'Home team *',
                      ),
                  ),
                  TextFormField(
                    controller: away,
                    enabled: !saving,
                    validator: (v) {
                      final text = (v ?? '').trim();
                      if (text.isEmpty) return 'Enter the away team.';
                      return text.toLowerCase() ==
                              home.text.trim().toLowerCase()
                          ? 'Choose a different team.'
                          : null;
                    },
                      decoration: const InputDecoration(
                        labelText: 'Away team *',
                      ),
                  ),
                ),
                const SizedBox(height: 10),
                _twoColumns(
                  TextFormField(
                    controller: homeLogo,
                    enabled: !saving,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    validator: (v) {
                      final text = (v ?? '').trim();
                      if (text.isEmpty) return null;
                      final uri = Uri.tryParse(text);
                      return uri != null &&
                                (uri.scheme == 'https' ||
                                    uri.scheme == 'http') &&
                              uri.host.isNotEmpty &&
                              uri.userInfo.isEmpty &&
                              !text.contains(RegExp(r'\s'))
                          ? null
                          : 'Enter an HTTP(S) logo URL.';
                    },
                      decoration: const InputDecoration(
                        labelText: 'Home logo URL',
                      ),
                  ),
                  TextFormField(
                    controller: awayLogo,
                    enabled: !saving,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    validator: (v) {
                      final text = (v ?? '').trim();
                      if (text.isEmpty) return null;
                      final uri = Uri.tryParse(text);
                      return uri != null &&
                                (uri.scheme == 'https' ||
                                    uri.scheme == 'http') &&
                              uri.host.isNotEmpty &&
                              uri.userInfo.isEmpty &&
                              !text.contains(RegExp(r'\s'))
                          ? null
                          : 'Enter an HTTP(S) logo URL.';
                    },
                      decoration: const InputDecoration(
                        labelText: 'Away logo URL',
                      ),
                  ),
                ),
                const SizedBox(height: 10),
                _twoColumns(
                  OutlinedButton.icon(
                    onPressed: saving ? null : _pickDate,
                    icon: const Icon(Icons.calendar_month_rounded),
                    label: Text(DateFormat('dd MMM yyyy').format(kickoff)),
                  ),
                  OutlinedButton.icon(
                    onPressed: saving ? null : _pickTime,
                    icon: const Icon(Icons.schedule_rounded),
                      label: Text(
                        DateFormat('h:mm a', 'en_US').format(kickoff),
                      ),
                  ),
                ),
                const SizedBox(height: 10),
                const SizedBox(height: 10),
                _twoColumns(
                  AdminLogoPreview(
                      controller: homeLogo,
                      label: 'Home logo preview',
                    ),
                  AdminLogoPreview(
                      controller: awayLogo,
                      label: 'Away logo preview',
                    ),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: order,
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
                    decoration: const InputDecoration(
                      labelText: 'Display order *',
                    ),
                ),
                const SizedBox(height: 8),
                _twoColumns(
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Featured'),
                    value: featured,
                    onChanged: saving
                          ? null
                          : (value) => setState(() => featured = value),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Published'),
                    value: published,
                    onChanged: saving
                          ? null
                          : (value) => setState(() => published = value),
                  ),
                ),
                _twoColumns(
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Live'),
                    value: live,
                    onChanged: saving
                          ? null
                          : (value) => setState(() => live = value),
                  ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Active'),
                    value: active,
                    onChanged: saving
                          ? null
                          : (value) => setState(() => active = value),
                  ),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: saving ? null : _save,
                    icon: saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_rounded),
                    label: Text(saving ? 'Saving…' : 'Save match'),
                  ),
                ),
              ],
            ),
            ),
          ),
        ),
      ),
    ),
  );
}

DateTime _kickoffOf(Map<String, dynamic> match) =>
    DateTime.tryParse(match['kickoff_at']?.toString() ?? '')?.toLocal() ??
    DateTime.now();

String _matchSummary(Map<String, dynamic> match) {
  final kickoff = DateTime.tryParse('${match['kickoff_at'] ?? ''}');
  final league = '${match['league'] ?? ''}'.trim();
  final countRows = match['stream_links'];
  final count =
      countRows is List && countRows.isNotEmpty && countRows.first is Map
      ? (countRows.first as Map)['count']
      : null;
  return [
    '${match['home_team'] ?? 'Home'} vs ${match['away_team'] ?? 'Away'}',
    if (league.isNotEmpty) league,
    if (kickoff != null)
      '${DateFormat('dd MMM yyyy, h:mm a', 'en_US').format(myanmarTime(kickoff))} MMT',
    if (count != null) '$count live links',
  ].join('\n');
}
