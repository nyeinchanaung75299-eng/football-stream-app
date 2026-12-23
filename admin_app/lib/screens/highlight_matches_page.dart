import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/admin_feedback.dart';
import '../widgets/unsaved_changes_guard.dart';

SupabaseClient get _client => Supabase.instance.client;

String _title(Map row) => "${row['home_team']} vs ${row['away_team']}";

Future<String?> chooseHighlightMatch(
    BuildContext context, List<Map<String, dynamic>> matches) async {
  if (!context.mounted) return null;
  return showDialog<String>(
    context: context,
    builder: (dialog) => SimpleDialog(
      title: const Text('Add highlight to'),
      children: [
        for (final match in matches)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, match['id'].toString()),
            child: ListTile(
              title: Text(_title(match)),
              subtitle:
                  Text("${match['league']} • ${match['kickoff_at'] ?? ''}"),
            ),
          ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog, ''),
          child: const Text('Save as a standalone highlight'),
        ),
      ],
    ),
  );
}

class HighlightMatchesPage extends StatefulWidget {
  const HighlightMatchesPage({super.key});

  @override
  State<HighlightMatchesPage> createState() => _HighlightMatchesPageState();
}

class _HighlightMatchesPageState extends State<HighlightMatchesPage> {
  int pageSize = 30;
  int offset = 0;
  int _total = 0;
  PostgrestList? _rows;
  bool _loading = true;
  bool _refreshing = false;
  Object? _error;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<PostgrestList> _load(int generation) async {
    final response = await _client
        .from('highlight_matches')
        .select(
            'id,league,home_team,away_team,home_logo_url,away_logo_url,home_score,away_score,is_finished,kickoff_at,highlights(id,title,video_url,stream_type,referer,origin,user_agent)')
        .order('kickoff_at', ascending: false)
        .order('id')
        .range(offset, offset + pageSize - 1)
        .count(CountOption.exact)
        .timeout(const Duration(seconds: 12));
    if (generation == _generation) _total = response.count;
    return response.data;
  }

  /// Keep the stale page visible while refreshing (Admin-21).
  Future<void> _refresh() async {
    if (!mounted) return;
    final generation = ++_generation;
    setState(() {
      _refreshing = _rows != null;
      _loading = _rows == null;
    });
    try {
      final rows = await _load(generation);
      if (mounted && generation == _generation) {
        // Clamp offset after deletions shrink the total (A-41).
        if (rows.isEmpty && offset > 0) {
          offset = offset >= pageSize ? offset - pageSize : 0;
          return await _refresh();
        }
        setState(() {
          _rows = rows;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
      }
    }
  }

  Future<void> _write(Future<void> Function() write) async {
    try {
      await write();
      if (mounted) _refresh();
    } catch (error) {
      if (mounted) {
        showAdminError(context, 'Unable to save changes. Please retry.', error);
      }
    }
  }

  Future<void> _editMatch(Map row) async {
    final changes = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _EditHighlightMatch(row: row),
    );
    if (!mounted || changes == null) return;
    await _write(() async {
      final saved = await _client
          .from('highlight_matches')
          .update(changes)
          .eq('id', row['id'])
          .select('id')
          .timeout(const Duration(seconds: 12));
      if (saved.isEmpty) throw StateError('Update was not confirmed.');
    });
  }

  Future<void> _line(Map match, [Map? line]) async {
    final changes = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => _EditHighlightLine(row: line),
    );
    if (!mounted || changes == null) return;
    await _write(() async {
      if (line == null) {
        await _client
            .from('highlights')
            .insert({...changes, 'match_id': match['id'], 'is_active': true})
            .select('id')
            .single()
            .timeout(const Duration(seconds: 12));
      } else {
        final saved = await _client
            .from('highlights')
            .update(changes)
            .eq('id', line['id'])
            .select('id')
            .timeout(const Duration(seconds: 12));
        if (saved.isEmpty) throw StateError('Update was not confirmed.');
      }
    });
  }

  Future<void> _delete(String table, String id, String title) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: const Text(
            'You can undo for a few seconds after deleting.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              style: destructiveFilledStyle(dialog),
              child: const Text('Delete')),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      // Snapshot (and child lines for a match) so Undo restores exactly.
      final snapshot = await _client
          .from(table)
          .select(table == 'highlight_matches'
              ? 'id,league,home_team,away_team,home_logo_url,away_logo_url,home_score,away_score,is_finished,kickoff_at'
              : 'id,match_id,title,thumbnail_url,video_url,stream_type,referer,origin,user_agent,source_provider,source_entry_id,source_line_id,is_active')
          .eq('id', id)
          .timeout(const Duration(seconds: 12));
      final saved = List<Map<String, dynamic>>.from(snapshot);
      var savedLines = <Map<String, dynamic>>[];
      if (table == 'highlight_matches') {
        final lines = await _client
            .from('highlights')
            .select(
                'id,match_id,title,thumbnail_url,video_url,stream_type,referer,origin,user_agent,source_provider,source_entry_id,source_line_id,is_active')
            .eq('match_id', id)
            .timeout(const Duration(seconds: 12));
        savedLines = List<Map<String, dynamic>>.from(lines);
      }
      final deleted = await _client
          .from(table)
          .delete()
          .eq('id', id)
          .select('id')
          .timeout(const Duration(seconds: 12));
      if (deleted.isEmpty) throw StateError('Delete was not confirmed.');
      if (!mounted) return;
      _refresh();
      showAdminMessage(
        context,
        table == 'highlight_matches'
            ? 'Highlight match deleted.'
            : 'Highlight line deleted.',
        actionLabel: saved.isEmpty ? null : 'Undo',
        onAction: () async {
          try {
            await _client.from(table).upsert(saved, onConflict: 'id', ignoreDuplicates: true).timeout(const Duration(seconds: 12));
            if (savedLines.isNotEmpty) {
              await _client.from('highlights').upsert(savedLines, onConflict: 'id', ignoreDuplicates: true).timeout(const Duration(seconds: 12));
            }
            if (mounted) {
              showAdminMessage(context, 'Restored.');
              _refresh();
            }
          } catch (error) {
            if (mounted) {
              showAdminError(
                  context, 'Could not restore. Add it again manually.', error);
            }
          }
        },
      );
    } catch (error) {
      if (mounted) {
        showAdminError(context, 'Delete failed. Refresh and retry.', error);
      }
    }
  }

  Widget _logo(dynamic url) => SizedBox(
        width: 40,
        height: 40,
        child: url == null || url.toString().isEmpty
            ? const Icon(Icons.shield_outlined)
            : Image.network(url.toString(),
                cacheWidth: 96,
                errorBuilder: (_, __, ___) =>
                    const Icon(Icons.shield_outlined)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Highlights edit & delete'),
          actions: [
            IconButton(
              tooltip: 'Refresh highlights',
              onPressed: _refresh,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
        ),
        body: Builder(builder: (context) {
            if (_rows == null && _loading)
              return const Center(child: CircularProgressIndicator());
            if (_rows == null && _error != null)
              return AdminErrorPanel(
                message: 'Could not load highlights. Check your connection and retry.',
                onRetry: _refresh,
                retryLabel: 'Retry loading highlights',
              );
            final rows = _rows!;
            return AdminMaxWidth(child: RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(12),
              children: [
                AdminPagination(
                  page: offset ~/ pageSize,
                  pageSize: pageSize,
                  total: _total,
                  shown: rows.length,
                  pageSizeChoices: const [10, 30, 50],
                  onPage: (value) {
                    offset = value * pageSize;
                    _refresh();
                  },
                  onPageSize: (value) {
                    pageSize = value;
                    offset = 0;
                    _refresh();
                  },
                ),
                if (rows.isEmpty) const Text('No matches on this page.'),
                for (final row in rows)
                  Card(
                      child: Column(
                    children: [
                      ListTile(
                        leading: _logo(row['home_logo_url']),
                        title: Text(_title(row)),
                        subtitle: Text(
                            "${row['league']} • ${row['home_score'] == null ? 'No score' : "${row['home_score']}–${row['away_score']}"}${row['is_finished'] == true ? ' • FT' : ''}"),
                        trailing: _logo(row['away_logo_url']),
                      ),
                      Wrap(children: [
                        TextButton.icon(
                            onPressed: () => _editMatch(row),
                            icon: const Icon(Icons.edit),
                            label: const Text('Edit match')),
                        TextButton.icon(
                            onPressed: () => _delete(
                                'highlight_matches',
                                row['id'].toString(),
                                'Delete this highlight match and its highlight lines?'),
                            icon: const Icon(Icons.delete_outline),
                            label: const Text('Delete match')),
                      ]),
                      for (final line
                          in (row['highlights'] as List).whereType<Map>())
                        ListTile(
                          title: Text(line['title'].toString()),
                          subtitle: Text(
                              line['stream_type'].toString().toUpperCase()),
                          trailing:
                              Row(mainAxisSize: MainAxisSize.min, children: [
                            IconButton(
                                tooltip: 'Edit line',
                                icon: const Icon(Icons.edit),
                                onPressed: () => _line(row, line)),
                            IconButton(
                                tooltip: 'Delete line',
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _delete(
                                    'highlights',
                                    line['id'].toString(),
                                    'Delete this highlight line?')),
                          ]),
                        ),
                      TextButton.icon(
                          onPressed: () => _line(row),
                          icon: const Icon(Icons.add),
                          label: const Text('Add highlight line')),
                    ],
                  )),
                if (_refreshing) const LinearProgressIndicator(),
                AdminPagination(
                  page: offset ~/ pageSize,
                  pageSize: pageSize,
                  total: _total,
                  shown: rows.length,
                  pageSizeChoices: const [10, 30, 50],
                  onPage: (value) {
                    offset = value * pageSize;
                    _refresh();
                  },
                  onPageSize: (value) {
                    pageSize = value;
                    offset = 0;
                    _refresh();
                  },
                ),
              ],
            )));
          }),
      );
}

class _EditHighlightMatch extends StatefulWidget {
  const _EditHighlightMatch({required this.row});
  final Map row;

  @override
  State<_EditHighlightMatch> createState() => _EditHighlightMatchState();
}

class _EditHighlightMatchState extends State<_EditHighlightMatch> {
  final form = GlobalKey<FormState>();
  static const labels = {
    'league': 'League *',
    'home_team': 'Home team *',
    'away_team': 'Away team *',
    'home_logo_url': 'Home logo URL',
    'away_logo_url': 'Away logo URL',
    'home_score': 'Home score',
    'away_score': 'Away score',
  };
  late final fields = {
    for (final key in labels.keys)
      key: TextEditingController(text: widget.row[key]?.toString() ?? ''),
  };
  late bool finished = widget.row['is_finished'] == true;

  @override
  void dispose() {
    for (final field in fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  String? _validate(String key, String value) {
    if (key.endsWith('_score')) {
      final peer = key == 'home_score' ? 'away_score' : 'home_score';
      if (value.isEmpty && fields[peer]!.text.trim().isEmpty) return null;
      final score = int.tryParse(value);
      return score == null || score < 0 || score > 2147483647
          ? 'Enter both scores as non-negative integers'
          : null;
    }
    if (key.endsWith('_url'))
      return value.isEmpty || _validUrl(value) ? null : 'Enter an HTTP(S) URL';
    if ((key == 'home_team' || key == 'away_team') &&
        fields['home_team']!.text.trim().toLowerCase() ==
            fields['away_team']!.text.trim().toLowerCase() &&
        value.isNotEmpty) {
      return 'Home and away teams must be different';
    }
    return value.isEmpty ? 'Required' : null;
  }

  bool get _dirty =>
      fields.entries.any(
          (e) => e.value.text != (widget.row[e.key]?.toString() ?? '')) ||
      finished != (widget.row['is_finished'] == true);

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_dirty,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop) return;
          if (await confirmDiscard(context) && context.mounted) {
            Navigator.pop(context, result);
          }
        },
        child: AlertDialog(
        title: const Text('Edit highlight match'),
        content: SingleChildScrollView(
            child: Form(
          key: form,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (final field in labels.entries)
              TextFormField(
                controller: fields[field.key],
                onChanged: (_) => setState(() {}),
                keyboardType: field.key.endsWith('_score')
                    ? TextInputType.number
                    : field.key.endsWith('_url')
                        ? TextInputType.url
                        : TextInputType.text,
                autocorrect: !field.key.endsWith('_url'),
                enableSuggestions: !field.key.endsWith('_url'),
                decoration: InputDecoration(labelText: field.value),
                validator: (value) =>
                    _validate(field.key, (value ?? '').trim()),
              ),
            AdminLogoPreview(
                controller: fields['home_logo_url']!,
                label: 'Home logo preview'),
            AdminLogoPreview(
                controller: fields['away_logo_url']!,
                label: 'Away logo preview'),
            CheckboxListTile(
                title: const Text('Full time (FT)'),
                value: finished,
                onChanged: (value) => setState(() => finished = value == true)),
          ]),
        )),
        actions: [
          TextButton(
              onPressed: () async {
                if (!_dirty || await confirmDiscard(context)) {
                  if (context.mounted) Navigator.pop(context);
                }
              },
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () {
                if (!form.currentState!.validate()) return;
                Navigator.pop(context, <String, dynamic>{
                  for (final entry in fields.entries)
                    entry.key: entry.key.endsWith('_score')
                        ? int.tryParse(entry.value.text.trim())
                        : entry.value.text.trim().isEmpty
                            ? null
                            : entry.value.text.trim(),
                  'is_finished': finished,
                });
              },
              child: const Text('Save')),
        ],
        ),
      );
}

bool _validUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

class _EditHighlightLine extends StatefulWidget {
  const _EditHighlightLine({this.row});
  final Map? row;
  @override
  State<_EditHighlightLine> createState() => _EditHighlightLineState();
}

class _EditHighlightLineState extends State<_EditHighlightLine> {
  final form = GlobalKey<FormState>();
  late final title = TextEditingController(
      text: widget.row?['title']?.toString() ?? 'Highlights');
  late final url =
      TextEditingController(text: widget.row?['video_url']?.toString());
  // A2-13: headers are editable/clearable here; changing the URL host
  // must not silently inherit the old line's referer/origin/UA.
  late final referer =
      TextEditingController(text: widget.row?['referer']?.toString() ?? '');
  late final origin =
      TextEditingController(text: widget.row?['origin']?.toString() ?? '');
  late final userAgent = TextEditingController(
      text: widget.row?['user_agent']?.toString() ?? '');
  late String type = widget.row?['stream_type']?.toString() ?? 'auto';

  bool get _hostChanged {
    final oldHost =
        Uri.tryParse(widget.row?['video_url']?.toString() ?? '')?.host;
    final newHost = Uri.tryParse(url.text.trim())?.host;
    return oldHost != null &&
        oldHost.isNotEmpty &&
        newHost != null &&
        newHost.isNotEmpty &&
        oldHost != newHost;
  }

  bool get _headersUntouched =>
      referer.text == (widget.row?['referer']?.toString() ?? '') &&
      origin.text == (widget.row?['origin']?.toString() ?? '') &&
      userAgent.text == (widget.row?['user_agent']?.toString() ?? '');

  @override
  void dispose() {
    title.dispose();
    url.dispose();
    referer.dispose();
    origin.dispose();
    userAgent.dispose();
    super.dispose();
  }

  bool get _dirty =>
      title.text != (widget.row?['title']?.toString() ?? 'Highlights') ||
      url.text != (widget.row?['video_url']?.toString() ?? '') ||
      !_headersUntouched ||
      type != (widget.row?['stream_type']?.toString() ?? 'auto');

  @override
  Widget build(BuildContext context) => PopScope(
        canPop: !_dirty,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop) return;
          if (await confirmDiscard(context) && context.mounted) {
            Navigator.pop(context, result);
          }
        },
        child: AlertDialog(
        title: Text(
            widget.row == null ? 'Add highlight line' : 'Edit highlight line'),
        content: SingleChildScrollView(
            child: Form(
          key: form,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextFormField(
                controller: title,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'Label *'),
                validator: (value) =>
                    (value ?? '').trim().isEmpty ? 'Required' : null),
            TextFormField(
                controller: url,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'Video URL *'),
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                validator: (value) => _validUrl((value ?? '').trim())
                    ? null
                    : 'Enter an HTTP(S) URL'),
            if (_hostChanged && _headersUntouched)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(children: [
                  const Expanded(
                    child: Text(
                      'URL host changed. The saved referer/origin below '
                      'belong to the old host.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(() {
                      referer.clear();
                      origin.clear();
                      userAgent.clear();
                    }),
                    child: const Text('Clear headers'),
                  ),
                ]),
              ),
            TextFormField(
                controller: referer,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    labelText: 'Referer (optional)'),
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                validator: (value) =>
                    (value ?? '').trim().isEmpty ||
                            _validUrl(value!.trim())
                        ? null
                        : 'Enter an HTTP(S) URL or leave empty'),
            TextFormField(
                controller: origin,
                onChanged: (_) => setState(() {}),
                decoration:
                    const InputDecoration(labelText: 'Origin (optional)'),
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                validator: (value) =>
                    (value ?? '').trim().isEmpty ||
                            _validUrl(value!.trim())
                        ? null
                        : 'Enter an HTTP(S) URL or leave empty'),
            TextFormField(
                controller: userAgent,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                    labelText: 'User agent (optional)'),
                autocorrect: false,
                enableSuggestions: false),
            DropdownButtonFormField<String>(
              initialValue: type,
              items: [
                for (final value in {'auto', 'hls', 'dash', 'mp4', 'flv', type})
                  DropdownMenuItem(
                      value: value, child: Text(value.toUpperCase()))
              ],
              onChanged: (value) {
                if (value != null) setState(() => type = value);
              },
            ),
          ]),
        )),
        actions: [
          TextButton(
              onPressed: () async {
                if (!_dirty || await confirmDiscard(context)) {
                  if (context.mounted) Navigator.pop(context);
                }
              },
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () {
                if (form.currentState!.validate())
                  Navigator.pop(context, <String, dynamic>{
                    'title': title.text.trim(),
                    'video_url': url.text.trim(),
                    'stream_type': type,
                    'referer': referer.text.trim().isEmpty
                        ? null
                        : referer.text.trim(),
                    'origin': origin.text.trim().isEmpty
                        ? null
                        : origin.text.trim(),
                    'user_agent': userAgent.text.trim().isEmpty
                        ? null
                        : userAgent.text.trim(),
                  });
              },
              child: const Text('Save')),
        ],
        ),
      );
}
