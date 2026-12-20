import '../services/error_logging.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/unsaved_changes_guard.dart';
import '../widgets/admin_feedback.dart';

class BulkMatchLinesPage extends StatefulWidget {
  const BulkMatchLinesPage(
      {super.key, required this.matchId, required this.rows});

  final String matchId;
  final List<Map<String, dynamic>> rows;

  @override
  State<BulkMatchLinesPage> createState() => _BulkMatchLinesPageState();
}

class _BulkMatchLinesPageState extends State<BulkMatchLinesPage> {
  final _exit = FormExitHandle();
  late final List<Map<String, dynamic>> _rows = [
    for (final row in {
      for (final row in widget.rows) row['id'].toString(): row
    }.values)
      row
  ];
  late final Map<String, bool> _active = {
    for (final row in widget.rows)
      row['id'].toString(): row['is_active'] == true,
  };
  bool _saving = false;

  void _setAll(bool value) {
    final previous = Map<String, bool>.from(_active);
    setState(() => _active.updateAll((_, __) => value));
    showAdminMessage(
      context,
      value ? 'All lines enabled.' : 'All lines disabled.',
      actionLabel: 'Undo',
      onAction: () {
        if (mounted) {
          setState(() {
            _active
              ..clear()
              ..addAll(previous);
          });
        }
      },
    );
  }

  void _move(int index, int delta) {
    final target = index + delta;
    if (_saving || target < 0 || target >= _rows.length) return;
    setState(() {
      final row = _rows.removeAt(index);
      _rows.insert(target, row);
    });
  }
  String? _error;

  bool _hasChanges() {
    if (_rows.length != widget.rows.length) return true;
    final original = {
      for (final row in widget.rows) row['id'].toString(): row
    };
    return _rows.indexed.any((entry) {
      final (index, row) = entry;
      return widget.rows[index]['id'] != row['id'] ||
          _active[row['id'].toString()] !=
              (original[row['id'].toString()]?['is_active'] == true);
    });
  }

  @override
  void dispose() {
    _exit.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_active.containsValue(true)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Save with no active lines?'),
          content: const Text('Viewers will be unable to play this match.'),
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
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await Supabase.instance.client.rpc('update_admin_match_lines', params: {
        'p_match_id': widget.matchId,
        'p_lines': [
          for (final (index, row) in _rows.indexed)
            {
              'id': row['id'],
              'was_active': row['is_active'],
              'was_order': row['sort_order'],
              'active': _active[row['id'].toString()],
              'sort_order': index,
            },
        ],
      }).timeout(const Duration(seconds: 15));
      if (mounted) {
        setState(() => _saving = false);
        _exit.savedPop(context, true);
      }
    } on PostgrestException catch (error) {
      if (mounted)
        setState(() => _error = error.code == '40001'
            ? 'These lines changed. Go back, refresh them and try again.'
            : 'Could not save line changes.');
    } catch (caught, stack) {
      logCaughtError('bulk lines save', caught, stack);
      if (mounted)
        setState(() =>
            _error = 'Save could not be confirmed. Refresh before retrying.');
    } finally {
      if (mounted && _saving) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => UnsavedChangesGuard(
        controllers: const [],
        handle: _exit,
        dirty: _hasChanges,
        busy: _saving,
        child: Scaffold(
          appBar: AppBar(title: const Text('Manage lines')),
          body: AdminMaxWidth(child: Column(
            children: [
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                        child: Text(_active.values
                                .where((active) => active)
                                .length
                                .toString() +
                            ' active')),
                    TextButton(
                      onPressed: _saving ? null : () => _setAll(true),
                      child: const Text('Enable all'),
                    ),
                    TextButton(
                      onPressed: _saving ? null : () => _setAll(false),
                      child: const Text('Disable all'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ReorderableListView.builder(
                  buildDefaultDragHandles: false,
                  itemCount: _rows.length,
                  onReorder: (from, to) {
                    if (!_saving)
                      setState(() => _rows.insert(
                          to > from ? to - 1 : to, _rows.removeAt(from)));
                  },
                  itemBuilder: (context, index) {
                    final row = _rows[index];
                    final id = row['id'].toString();
                    return ListTile(
                      key: ValueKey(id),
                      leading: Semantics(
                        label: 'Drag to reorder, or use move up and down',
                        child: ReorderableDragStartListener(
                          index: index,
                          enabled: !_saving,
                          child: const Icon(Icons.drag_handle),
                        ),
                      ),
                      title: Text(
                          (row['label'] ?? 'Line ' + (index + 1).toString())
                              .toString()),
                      subtitle: Text(
                          'Position ${index + 1} of ${_rows.length} · '
                          '${_active[id] == true ? 'Active' : 'Inactive'} · '
                          '${row['stream_type'] ?? ''} · '
                          '${row['health_status'] ?? 'not checked'}'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Move line up',
                            onPressed: _saving || index == 0
                                ? null
                                : () => _move(index, -1),
                            icon: const Icon(Icons.arrow_upward),
                          ),
                          IconButton(
                            tooltip: 'Move line down',
                            onPressed: _saving || index == _rows.length - 1
                                ? null
                                : () => _move(index, 1),
                            icon: const Icon(Icons.arrow_downward),
                          ),
                          Switch(
                              value: _active[id] == true,
                              onChanged: _saving
                                  ? null
                                  : (value) =>
                                      setState(() => _active[id] = value),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              if (_error case final message?)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(message,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error)),
                ),
              if (_hasChanges() && !_active.containsValue(true))
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('This match has no active lines.'),
                ),
              SafeArea(
                minimum: const EdgeInsets.all(12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                  onPressed: _saving || !_hasChanges() ? null : _save,
                  child: Text(_saving ? 'Saving…' : 'Save lines'),
                  ),
                ),
              ),
            ],
          )),
        ),
      );
}
