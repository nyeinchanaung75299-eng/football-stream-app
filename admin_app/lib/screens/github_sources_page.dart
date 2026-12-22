import '../services/error_logging.dart';
import 'dart:convert';
import '../widgets/admin_feedback.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../services/connected_channel_source.dart';
import '../services/myanmar_time.dart';

class GithubSourcesPage extends StatefulWidget {
  const GithubSourcesPage({super.key});

  @override
  State<GithubSourcesPage> createState() => _GithubSourcesPageState();
}

class _GithubSourcesPageState extends State<GithubSourcesPage> {
  final _service = ConnectedChannelSource();
  late Future<Map<String, dynamic>> _listing = _service.request(
    'github_sources',
  );
  bool _busy = false;
  String _query = '';
  final _search = TextEditingController();
  @override
  void dispose() { _search.dispose(); super.dispose(); }

  Future<void> _reload() async {
    final listing = _service.request('github_sources');
    setState(() => _listing = listing);
    try {
      await listing;
    } catch (error, stack) {
      logCaughtError('github sources page', error, stack);
      // FutureBuilder displays the retry action.
    }
  }

  Future<void> _change(
    String action, [
    Map<String, dynamic> fields = const {},
    void Function()? onSuccess,
  ]) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _service.request(action, fields);
      if (!mounted) return;
      (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
        SnackBar(
          content: Text(switch (action) {
            'github_rename' => 'Source name saved.',
            'github_remove' =>
              'Source removed. Refresh to check sync progress.',
            _ => 'Sync requested. Refresh to check progress.',
          }),
        ),
      );
      await _reload();
      onSuccess?.call();
    } catch (error) {
      if (mounted) {
        final message = error is StateError
            ? error.message.toString()
            : 'Could not connect to the GitHub Sources service.';
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar())
            .showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggle(String repository, bool enabled) async {
    if (!enabled) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Turn off $repository?'),
          content: const Text(
            'This source stops syncing. Its events and links are hidden. '
            'Matches shared by other active sources may take a moment to refresh.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              style: destructiveFilledStyle(context),
              child: const Text('Turn off source'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    await _change('github_toggle', {
      'url': 'https://github.com/$repository',
      'enabled': enabled,
    });
  }

  Future<void> _rename(String repository, String? currentName) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _RenameGithubSourceDialog(
        repository: repository,
        currentName: currentName,
      ),
    );
    if (!mounted || name == null) return;
    await _change('github_rename', {
      'url': 'https://github.com/$repository',
      'display_name': name,
    });
  }

  Future<void> _remove(String repository) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('Remove $repository?'),
        content: const Text(
          'This removes the saved source and its mapping. Its catalog entries '
          'stop syncing. You can add the repository again later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            style: destructiveFilledStyle(dialog),
            child: const Text('Remove source'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    // Snapshot the mapping first so Undo can re-add the source exactly
    // (Admin-28). If the snapshot fails, removal still works without Undo.
    Map? mapping;
    try {
      final source = await _service.request(
        'github_mapping',
        {'url': 'https://github.com/$repository'},
      );
      mapping = source['mapping'] as Map?;
    } catch (error) { logCaughtError('github mapping load', error); }
    if (!mounted) return;
    await _change(
      'github_remove',
      {'url': 'https://github.com/$repository'},
      () {
        if (!mounted) return;
        showAdminMessage(
          context,
          'Source removed.',
          actionLabel: 'Undo',
          onAction: () => _change('github_add', {
            'url': 'https://github.com/$repository',
            if (mapping != null) 'mapping': mapping,
          }),
        );
      },
    );
  }

  Future<void> _editMapping(String repository) async {
    setState(() => _busy = true);
    try {
      final source = await _service.request(
        'github_mapping',
        {'url': 'https://github.com/$repository'},
      );
      if (!mounted) return;
      setState(() => _busy = false);
      final saved = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _GithubSourceForm(
          service: _service,
          repository: repository,
          initialMapping: source['mapping'] as Map?,
        ),
      );
      if (mounted && saved == true) {
        setState(() => _busy = true);
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
          const SnackBar(content: Text('JSON mapping saved. Sync requested.')),
        );
        await _reload();
      }
    } catch (error) {
      if (mounted) {
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(SnackBar(
          content: Text(error is StateError
              ? error.message.toString()
              : 'Could not load the saved JSON mapping.'),
        ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _backup() async {
    setState(() => _busy = true);
    try {
      final data = await _service.request('github_backup');
      await Clipboard.setData(ClipboardData(
        text: const JsonEncoder.withIndent('  ').convert(data['backup']),
      ));
      if (mounted)
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
          const SnackBar(content: Text('Source backup JSON copied.')),
        );
    } catch (error, stack) {
      logCaughtError('github sources page', error, stack);
      if (mounted)
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
          const SnackBar(content: Text('Could not copy the source backup.')),
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    final backup = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (_) => const _RestoreSourcesDialog(),
    );
    if (backup != null && mounted)
      await _change('github_restore', {'backup': backup});
  }

  Future<void> _priority(String repository, int current) async {
    // A2-28: stored priority may be outside slider range.
    var selected = current.clamp(0, 100).toDouble();
    final priority = await showDialog<int>(
      context: context,
      builder: (dialog) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
                title: Text('Source priority · ${selected.round()}'),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  const Text('Higher priority lines are preferred first.'),
                  Slider(
                  value: selected,
                  min: 0,
                  max: 100,
                  divisions: 100,
                  label: '${selected.round()}',
                  onChanged: (value) => update(() => selected = value),
                  ),
                ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(dialog, selected.round()),
                      child: const Text('Save')),
                ],
              )),
    );
    if (priority == null || priority == current.clamp(0, 100) || !mounted) return;
    await _change('github_priority',
        {'url': 'https://github.com/$repository', 'priority': priority});
  }

  Future<void> _add() async {
    final added = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _GithubSourceForm(service: _service),
    );
    if (mounted && added == true) await _reload();
  }

  Widget _sourceCard(Map row, List failed, List failedFiles) {
    final repository = row['repository'].toString();
    final displayName = row['display_name']?.toString();
    final enabled = row['enabled'] == true;
    final count = row['entries'] ?? 0;
    final files = (row['sync_files'] as List? ?? const []);
    final checked = DateTime.tryParse('${row['sync_checked_at']}');
    final priority = (row['priority'] as num?)?.toInt() ?? 0;
    final status = !enabled
        ? 'Source off'
        : switch (row['sync_status']) {
            'partial' => 'Partial sync · $count entries',
            'failed' => 'Sync failed · $count saved entries',
            'empty' => 'Sync complete · export is empty',
            'ok' => 'Auto-sync on · $count entries',
            _ => failed.contains(repository)
                ? 'Sync failed · $count saved entries'
                : count == 0
                    ? 'Waiting for first sync'
                    : 'Auto-sync on · $count entries',
          };
    final detail = [
      if (displayName != null) repository,
      status,
      if (checked != null)
        'Last check · ${myanmarLabel(checked)}',
      if (files.isNotEmpty) 'Unreadable · ${files.take(3).join(', ')}',
      if (priority > 0) 'Priority $priority',
    ].join(' • ');
    return Card(
      child: Row(
        children: [
          Expanded(
            child: ListTile(
              dense: true,
              title: Text(displayName ?? repository,
                  maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: Switch.adaptive(
                value: enabled,
                onChanged:
                    _busy ? null : (enabled) => _toggle(repository, enabled),
              ),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Source actions',
            enabled: !_busy,
            onSelected: (action) {
              if (action == 'rename') _rename(repository, displayName);
              if (action == 'remove') _remove(repository);
              if (action == 'mapping') _editMapping(repository);
              if (action == 'priority') _priority(repository, priority);
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'rename', child: Text('Rename')),
              const PopupMenuItem(
                  value: 'priority', child: Text('Line priority')),
              if (row['built_in'] == false) ...[
                const PopupMenuItem(
                  value: 'mapping',
                  child: Text('Edit JSON mapping'),
                ),
                const PopupMenuItem(value: 'remove', child: Text('Remove')),
              ],
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('GitHub Sources'),
          actions: [
            PopupMenuButton<String>(
              tooltip: 'Source backup',
              enabled: !_busy,
              onSelected: (action) =>
                  action == 'backup' ? _backup() : _restore(),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'backup', child: Text('Copy backup JSON')),
                PopupMenuItem(
                    value: 'restore', child: Text('Restore backup JSON')),
              ],
            ),
            IconButton(
              tooltip: 'Refresh status',
              onPressed: _busy ? null : _reload,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: AdminMaxWidth(child: FutureBuilder<Map<String, dynamic>>(
          future: _listing,
          builder: (context, snapshot) {
            if (!snapshot.hasData && !snapshot.hasError) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError && !snapshot.hasData) {
              return AdminErrorPanel(
                message: 'Could not load GitHub sources. Check your connection and retry.',
                onRetry: _reload,
                retryLabel: 'Retry loading sources',
              );
            }
            final data = snapshot.requireData;
            final state = data['state'] as Map? ?? const {};
            final failed =
                (state['unavailable_repositories'] as List?) ?? const [];
            final checked =
                DateTime.tryParse(state['last_checked_at'].toString())
                    ;
            return RefreshIndicator(
              onRefresh: _reload,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
                  if (snapshot.connectionState == ConnectionState.waiting ||
                      snapshot.hasError)
                    const LinearProgressIndicator(),
                  FilledButton.icon(
                    onPressed: _busy ? null : _add,
                    icon: const Icon(Icons.add),
                    label: const Text('Add GitHub source'),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          checked == null
                              ? 'Waiting for first sync'
                              : 'Last check · ' +
                                  myanmarLabel(checked),
                        ),
                      ),
                      TextButton(
                        onPressed: _busy ? null : () => _change('github_sync'),
                        child: const Text('Sync now'),
                      ),
                    ],
                  ),
                  if (state['status'] == 'unavailable')
                    const Text(
                      'Latest sync failed. The saved catalogue is still available.',
                    ),
                  if (_busy) const LinearProgressIndicator(),
                  TextField(
                    controller: _search,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Search sources',
                      prefixIcon: const Icon(Icons.search),
                      isDense: true,
                      suffixIcon: _query.isEmpty ? null : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close),
                        onPressed: () => setState(() { _search.clear(); _query = ''; }),
                      ),
                    ),
                    onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
                  ),
                  const SizedBox(height: 8),
                  for (final row in (data['entries'] as List? ?? const [])
                      .whereType<Map>()
                      .where((row) => _query.isEmpty ||
                          '${row['repository']} ${row['display_name'] ?? ''}'
                              .toLowerCase().contains(_query)))
                    _sourceCard(row, failed,
                        state['unavailable_source_files'] as List? ?? const []),
                ],
              ),
            );
          },
        )),
      );
}

class _RestoreSourcesDialog extends StatefulWidget {
  const _RestoreSourcesDialog();
  @override
  State<_RestoreSourcesDialog> createState() => _RestoreSourcesDialogState();
}

class _RestoreSourcesDialogState extends State<_RestoreSourcesDialog> {
  final _text = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _restore() async {
    if (_text.text.length > 512 * 1024) {
      setState(() => _error = 'Backup is too large (max 512 KB).');
      return;
    }
    try {
      final value = jsonDecode(_text.text);
      if (value is! Map<String, dynamic> ||
          value['version'] != 1 ||
          value['sources'] is! List ||
          (value['sources'] as List).isEmpty) {
        throw const FormatException();
      }
      final count = (value['sources'] as List).length;
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('Restore $count source(s)?'),
          content: const Text(
              'Existing entries in the backup will be updated.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Restore')),
          ],
        ),
      );
      if (ok == true && mounted) Navigator.pop(context, value);
    } catch (error, stack) {
      logCaughtError('github sources page', error, stack);
      setState(() => _error = 'Paste a valid NCA source backup.');
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Restore source backup'),
        content: TextField(
          controller: _text,
          minLines: 3,
          maxLines: 7,
          decoration: InputDecoration(
            labelText: 'Backup JSON',
            helperText: 'Existing entries included here are updated.',
            helperMaxLines: 2,
            errorText: _error,
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(onPressed: _restore, child: const Text('Restore')),
        ],
      );
}

class _RenameGithubSourceDialog extends StatefulWidget {
  const _RenameGithubSourceDialog({required this.repository, this.currentName});

  final String repository;
  final String? currentName;

  @override
  State<_RenameGithubSourceDialog> createState() =>
      _RenameGithubSourceDialogState();
}

class _RenameGithubSourceDialogState extends State<_RenameGithubSourceDialog> {
  late final _name = TextEditingController(text: widget.currentName);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Rename source'),
        content: TextField(
          controller: _name,
          autofocus: true,
          maxLength: 60,
          decoration: InputDecoration(
            labelText: 'Display name',
            hintText: 'Source 1',
            helperText: 'Leave blank to use ${widget.repository}',
            helperMaxLines: 2,
          ),
          onSubmitted: (name) => Navigator.pop(context, name.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, _name.text.trim()),
            child: const Text('Save'),
          ),
        ],
      );
}

class _GithubSourceForm extends StatefulWidget {
  const _GithubSourceForm({
    required this.service,
    this.repository,
    this.initialMapping,
  });
  final ConnectedChannelSource service;
  final String? repository;
  final Map? initialMapping;

  @override
  State<_GithubSourceForm> createState() => _GithubSourceFormState();
}

class _GithubSourceFormState extends State<_GithubSourceForm> {
  static const _labels = {
    'path': 'JSON file path',
    'rows': 'Events array field',
    'title': 'Event title field',
    'home': 'Home team field',
    'away': 'Away team field',
    'category': 'Sport or category field',
    'time': 'Kickoff or clock field',
    'date': 'Match date field',
    'timezone': 'Timezone offset field',
    'homeLogo': 'Home logo field',
    'awayLogo': 'Away logo field',
    'streams': 'Streams array field',
    'url': 'Stream URL field',
    'id': 'Stable event ID field',
  };
  bool get _editing => widget.repository != null;
  late final _url = TextEditingController(
    text: _editing ? 'https://github.com/${widget.repository}' : '',
  );
  late final _fields = {
    for (final key in _labels.keys)
      key: TextEditingController(text: widget.initialMapping?[key]?.toString()),
  };
  late bool _custom = _editing;
  bool _busy = false;
  final _search = TextEditingController();
  final _form = GlobalKey<FormState>();
  final _urlFocus = FocusNode();
  Map<String, dynamic>? _preview;
  String? _error;

  @override
  void dispose() {
    _search.dispose();
    _url.dispose();
    _urlFocus.dispose();
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  bool get _dirty =>
      (!_editing && _url.text.trim().isNotEmpty) ||
      _fields.entries.any((entry) =>
          entry.value.text.trim() !=
          (widget.initialMapping?[entry.key]?.toString() ?? ''));

  Future<void> _cancel() async {
    if (_busy) return;
    if (_dirty) {
      final discard = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
                title: const Text('Discard unsaved mapping?'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('Keep editing')),
                  FilledButton(
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('Discard')),
                ],
              ));
      if (discard != true || !mounted) return;
    }
    if (mounted) Navigator.pop(context);
  }

  Widget _previewMatch(Map item) {
    final kickoff = DateTime.tryParse('${item['kickoff_at']}')?.toUtc();
    final schedule = kickoff == null
        ? [item['source_date'], item['source_time']]
            .whereType<String>()
            .join(' ')
        : '${DateFormat('dd MMM h:mm a').format(kickoff.add(const Duration(hours: 6, minutes: 30)))} MMT';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${item['name'] ?? ''}'),
        if (schedule.isNotEmpty)
          Text(kickoff == null ? '$schedule · Source time' : schedule),
        if (item['lines'] != null) Text("${item['lines']} readable lines"),
        if ((item['unavailable_lines'] as num? ?? 0) > 0)
          Text(item['unavailable_lines'].toString() + ' lines unavailable or need configuration'),
        if (item['source_file'] is String)
          Text(item['source_file'].toString()),
        Row(children: [
          for (final value in [item['home_logo'], item['away_logo']])
            if (value is String && value.startsWith('https://'))
              Image.network(value, cacheWidth: 56,
                  height: 24,
                  width: 28,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink()),
        ]),
      ]),
    );
  }

  void _invalidate() {
    if (_preview != null || _error != null) {
      setState(() {
        _preview = null;
        _error = null;
      });
    }
  }

  String? _validateUrl(String? value) {
    final text = (value ?? '').trim();
    final uri = Uri.tryParse(text);
    final parts = uri?.pathSegments.where((part) => part.isNotEmpty).toList();
    return uri == null ||
            uri.scheme != 'https' ||
            uri.host.toLowerCase() != 'github.com' ||
            uri.userInfo.isNotEmpty ||
            uri.hasQuery ||
            uri.hasFragment ||
            parts == null ||
            parts.length != 2 ||
            parts.last.toLowerCase().endsWith('.git')
        ? 'Enter a public GitHub repository URL (https://github.com/owner/repo).'
        : null;
  }

  Future<void> _submit({required bool add}) async {
    if (_form.currentState?.validate() != true) {
      if (_validateUrl(_url.text) != null) _urlFocus.requestFocus();
      return;
    }
    final mapping = _custom
        ? {
            for (final field in _fields.entries)
              if (field.value.text.trim().isNotEmpty)
                field.key: field.value.text.trim(),
          }
        : (add ? (_preview?['mapping']) : null);
    final body = {
      'url': _url.text.trim(),
      if (mapping != null) 'mapping': mapping,
    };
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.service.request(
        add
            ? (_editing ? 'github_update_mapping' : 'github_add')
            : 'github_preview',
        body,
      );
      if (!mounted) return;
      if (add) {
        Navigator.pop(context, true);
      } else {
        setState(() => _preview = result);
      }
    } on GithubMappingRequired catch (error) {
      if (mounted) {
        setState(() {
          _custom = true;
          if (_fields['path']!.text.isEmpty) {
            _fields['path']!.text = error.suggestedPath ?? '';
          }
          _error =
              'Choose the fixture JSON file and map an event title or both team fields.';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is StateError
              ? error.message.toString()
              : 'Could not read the source.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview;
    final count = preview?['count'] as num? ?? 0;
    final format = preview?['format'];
    final football = preview?['football'] ?? 0;
    final combat = preview?['combat'] ?? 0;
    return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _cancel();
        },
        child: AlertDialog(
          title: Text(_editing ? 'Edit JSON mapping' : 'Add GitHub source'),
          scrollable: true,
          content: SizedBox(
            width: 440,
            child: Form(
              key: _form,
              child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _url,
                  focusNode: _urlFocus,
                  enabled: !_busy && !_editing,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  validator: _validateUrl,
                  decoration: const InputDecoration(
                    labelText: 'Public GitHub repository URL *',
                    hintText: 'https://github.com/owner/repo',
                  ),
                  onChanged: (_) => _invalidate(),
                ),
                if (!_editing)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Map a custom JSON file'),
                    value: _custom,
                    onChanged: _busy
                        ? null
                        : (value) {
                            setState(() {
                              _custom = value;
                              _preview = null;
                              _error = null;
                            });
                          },
                  ),
                if (_custom)
                  for (final field in _fields.entries)
                    TextFormField(
                      controller: field.value,
                      enabled: !_busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      validator: (value) {
                        final text = (value ?? '').trim();
                        if (field.key == 'path' && text.isEmpty) {
                          return 'Enter the fixture JSON file path.';
                        }
                        if (field.key == 'title' &&
                            text.isEmpty &&
                            (_fields['home']!.text.trim().isEmpty ||
                                _fields['away']!.text.trim().isEmpty)) {
                          return 'Map an event title or both team fields.';
                        }
                        return null;
                      },
                      decoration: InputDecoration(
                          labelText: field.key == 'path'
                              ? '${_labels[field.key]} *'
                              : _labels[field.key]),
                      onChanged: (_) => _invalidate(),
                    ),
                if (_busy) const LinearProgressIndicator(),
                if (_error case final error?)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      error,
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                if (preview != null) ...[
                  const SizedBox(height: 12),
                  Text('$count entries · $format'),
                  Text('Repository Matches / Live 2 · $football'),
                  Text('Combat Sports · $combat'),
                  Text(((preview['files'] as List?) ?? const []).take(3).join(', ')),
                  for (final item
                      in ((preview['sample'] as List?) ?? const []).whereType<Map>())
                    _previewMatch(item),
                ],
              ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: _busy ? null : _cancel,
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: _busy ? null : () => _submit(add: false),
              child: const Text('Preview'),
            ),
            if (preview != null)
              FilledButton(
                onPressed:
                    _busy || count == 0 ? null : () => _submit(add: true),
                child: Text(_editing ? 'Save mapping' : 'Enable auto-sync'),
              ),
          ],
        ));
  }
}
