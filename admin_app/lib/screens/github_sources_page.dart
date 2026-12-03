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
        const SnackBar(
          content: Text('Sync requested. Refresh to check progress.'),
        ),
      );
      await _reload();
    } catch (error) {
      if (mounted) {
        final message = error is StateError
            ? error.message.toString()
            : 'Could not connect to the GitHub Sources service.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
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

  Future<void> _add() async {
    final added = await showDialog<bool>(
      context: context,
      builder: (_) => _GithubSourceForm(service: _service),
    );
    if (mounted && added == true) await _reload();
  }

  Widget _sourceCard(Map row, List failed) {
    final repository = row['repository'].toString();
    final enabled = row['enabled'] == true;
    final count = row['entries'] ?? 0;
    final status = !enabled
        ? 'Source off'
        : failed.contains(repository)
            ? 'Source unavailable · saved entries kept'
            : 'Auto-sync on · $count entries';
    return Card(
      child: SwitchListTile(
        title: Text(repository),
        subtitle: Text(status),
        value: enabled,
        onChanged: _busy ? null : (enabled) => _toggle(repository, enabled),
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
                        'Latest sync failed. The saved catalogue is still available.'),
                  if (_busy) const LinearProgressIndicator(),
                  for (final row in (data['entries'] as List? ?? const [])
                      .whereType<Map>())
                    _sourceCard(row, failed),
                ],
              ),
            );
          },
        ),
      );
}

class _GithubSourceForm extends StatefulWidget {
  const _GithubSourceForm({required this.service});
  final ConnectedChannelSource service;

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
    'time': 'Kickoff field with timezone offset',
    'streams': 'Streams array field',
    'url': 'Stream URL field',
    'id': 'Stable event ID field',
  };
  final _url = TextEditingController();
  final _fields = {
    for (final key in _labels.keys) key: TextEditingController(),
  };
  bool _custom = false;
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
    final body = {
      'url': _url.text.trim(),
      if (_custom)
        'mapping': {
          for (final field in _fields.entries)
            if (field.value.text.trim().isNotEmpty)
              field.key: field.value.text.trim(),
        },
    };
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.service.request(
        add ? 'github_add' : 'github_preview',
        body,
      );
      if (!mounted) return;
      if (add) {
        Navigator.pop(context, true);
      } else {
        setState(() => _preview = result);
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
      title: const Text('Add GitHub source'),
      scrollable: true,
      content: SizedBox(
        width: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _url,
              enabled: !_busy,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Public GitHub repository URL',
                hintText: 'https://github.com/owner/repo',
              ),
              onChanged: (_) => _invalidate(),
            ),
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
            child: const Text('Enable auto-sync'),
          ),
      ],
    );
  }
}
