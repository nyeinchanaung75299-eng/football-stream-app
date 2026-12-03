import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../services/connected_channel_source.dart';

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

  Future<void> _reload() async {
    final listing = _service.request('github_sources');
    setState(() => _listing = listing);
    try {
      await listing;
    } catch (_) {
      // FutureBuilder displays the retry action.
    }
  }

  Future<void> _change(
    String action, [
    Map<String, dynamic> fields = const {},
  ]) async {
    setState(() => _busy = true);
    try {
      await _service.request(action, fields);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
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
    } catch (error) {
      if (mounted) {
        final message = error is StateError
            ? error.message.toString()
            : 'Could not connect to the GitHub Sources service.';
        ScaffoldMessenger.of(context)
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
            child: const Text('Remove source'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    await _change('github_remove', {'url': 'https://github.com/$repository'});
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
        builder: (_) => _GithubSourceForm(
          service: _service,
          repository: repository,
          initialMapping: source['mapping'] as Map?,
        ),
      );
      if (mounted && saved == true) {
        setState(() => _busy = true);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('JSON mapping saved. Sync requested.')),
        );
        await _reload();
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(error is StateError
              ? error.message.toString()
              : 'Could not load the saved JSON mapping.'),
        ));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _add() async {
    final added = await showDialog<bool>(
      context: context,
      builder: (_) => _GithubSourceForm(service: _service),
    );
    if (mounted && added == true) await _reload();
  }

  Widget _sourceCard(Map row, List failed, List failedFiles) {
    final repository = row['repository'].toString();
    final displayName = row['display_name']?.toString();
    final enabled = row['enabled'] == true;
    final count = row['entries'] ?? 0;
    final partialFiles =
        repository == 'darkbyteprojects/iptv_png' && failedFiles.isNotEmpty;
    final status = !enabled
        ? 'Source off'
        : failed.contains(repository)
            ? (partialFiles
                ? 'Partial sync · $count entries · ${failedFiles.take(3).join(', ')}'
                : 'Source unavailable · saved entries kept')
            : 'Auto-sync on · $count entries';
    return Card(
      child: Row(
        children: [
          Expanded(
            child: SwitchListTile(
              title: Text(displayName ?? repository),
              subtitle: Text(
                displayName == null ? status : '$repository\n$status',
              ),
              value: enabled,
              onChanged:
                  _busy ? null : (enabled) => _toggle(repository, enabled),
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'Source actions',
            enabled: !_busy,
            onSelected: (action) {
              if (action == 'rename') _rename(repository, displayName);
              if (action == 'remove') _remove(repository);
              if (action == 'mapping') _editMapping(repository);
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'rename', child: Text('Rename')),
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
            IconButton(
              tooltip: 'Refresh status',
              onPressed: _busy ? null : _reload,
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: FutureBuilder<Map<String, dynamic>>(
          future: _listing,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError || !snapshot.hasData) {
              return Center(
                child: FilledButton(
                  onPressed: _reload,
                  child: const Text('Retry loading sources'),
                ),
              );
            }
            final data = snapshot.requireData;
            final state = data['state'] as Map? ?? const {};
            final failed =
                (state['unavailable_repositories'] as List?) ?? const [];
            final checked =
                DateTime.tryParse(state['last_checked_at'].toString())
                    ?.toLocal();
            return RefreshIndicator(
              onRefresh: _reload,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.all(16),
                children: [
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
                                  DateFormat.MMMd().add_jm().format(checked),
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
                  for (final row in (data['entries'] as List? ?? const [])
                      .whereType<Map>())
                    _sourceCard(row, failed,
                        state['unavailable_source_files'] as List? ?? const []),
                ],
              ),
            );
          },
        ),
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
  Map<String, dynamic>? _preview;
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _invalidate() {
    if (_preview != null || _error != null) {
      setState(() {
        _preview = null;
        _error = null;
      });
    }
  }

  Future<void> _submit({required bool add}) async {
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
    return AlertDialog(
      title: Text(_editing ? 'Edit JSON mapping' : 'Add GitHub source'),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _url,
              enabled: !_busy && !_editing,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Public GitHub repository URL',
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
                TextField(
                  controller: field.value,
                  enabled: !_busy,
                  decoration: InputDecoration(labelText: _labels[field.key]),
                  onChanged: (_) => _invalidate(),
                ),
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (preview != null) ...[
              const SizedBox(height: 12),
              Text('$count entries · $format'),
              Text('Repository Matches / Live 2 · $football'),
              Text('Combat Sports · $combat'),
              Text((preview['files'] as List).take(3).join(', ')),
              for (final item in (preview['sample'] as List).whereType<Map>())
                Text((item['name'] ?? '').toString()),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: _busy ? null : () => _submit(add: false),
          child: const Text('Preview'),
        ),
        if (preview != null)
          FilledButton(
            onPressed: _busy || count == 0 ? null : () => _submit(add: true),
            child: Text(_editing ? 'Save mapping' : 'Enable auto-sync'),
          ),
      ],
    );
  }
}
