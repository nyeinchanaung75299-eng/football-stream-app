import '../services/error_logging.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/channel_group_order_service.dart';
import '../widgets/admin_feedback.dart';
import '../widgets/unsaved_changes_guard.dart';

/// Admin-managed persistent group order. No channel records are modified.
class ChannelGroupOrderPage extends StatefulWidget {
  const ChannelGroupOrderPage({super.key});

  @override
  State<ChannelGroupOrderPage> createState() => _ChannelGroupOrderPageState();
}

class _ChannelGroupOrderPageState extends State<ChannelGroupOrderPage> {
  List<String>? groups;
  List<String> _original = const [];
  bool saving = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  ChannelGroupOrderService get service =>
      ChannelGroupOrderService(Supabase.instance.client);

  Future<void> _load() async {
    try {
      final rows = await service.categoriesInOrder();
      if (mounted) setState(() { groups = rows; _original = [...rows]; error = null; });
    } catch (caught, stack) {
      logCaughtError('channel group order load', caught, stack);
      if (mounted) setState(() { error = 'Could not load channel group order.'; });
    }
  }

  void _move(int from, int to) {
    final items = groups;
    if (items == null || to < 0 || to >= items.length || saving) return;
    setState(() {
      final value = items.removeAt(from);
      items.insert(to, value);
    });
  }

  Future<void> _save() async {
    if (saving || groups == null) return;
    setState(() => saving = true);
    try {
      await service.save(groups!);
      if (!mounted) return;
      (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
        const SnackBar(content: Text('Channel group order saved.')),
      );
      Navigator.pop(context, true);
    } catch (caught, stack) {
      logCaughtError('channel group order save', caught, stack);
      if (mounted) setState(() { error = 'Saving failed. Please retry.'; });
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  bool get _dirty =>
      groups != null && groups!.join('\u0000') != _original.join('\u0000');

  @override
  Widget build(BuildContext context) => UnsavedChangesGuard(
    controllers: const [],
    dirty: () => _dirty,
    busy: saving,
    child: Scaffold(
    appBar: AppBar(title: const Text('Reorder channel groups')),
    body: groups == null
        ? error == null
            ? const Center(child: CircularProgressIndicator())
            : AdminErrorPanel(
                message: 'Could not load channel group order. Check your connection and retry.',
                onRetry: _load,
                retryLabel: 'Retry loading groups',
              )
        : AdminMaxWidth(child: Column(children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Text('Use the arrows to arrange channel groups. Save to apply the order to Admin channel lists and TV guide.'),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
            Expanded(
              child: ListView.builder(
                itemCount: groups!.length,
                itemBuilder: (context, index) => ListTile(
                  // A2-37: duplicate group names need occurrence keys.
                  key: ValueKey(
                      '${groups![index]}\u0000${groups!.take(index).where((g) => g == groups![index]).length}'),
                  leading: CircleAvatar(child: Text('${index + 1}')),
                  title: Text(groups![index]),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: 'Move up',
                      onPressed: index == 0 || saving ? null : () => _move(index, index - 1),
                      icon: const Icon(Icons.arrow_upward_rounded),
                    ),
                    IconButton(
                      tooltip: 'Move down',
                      onPressed: index == groups!.length - 1 || saving ? null : () => _move(index, index + 1),
                      icon: const Icon(Icons.arrow_downward_rounded),
                    ),
                  ]),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: saving || !_dirty ? null : _save,
                  icon: saving
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.save_rounded),
                  label: Text(saving ? 'Saving…' : _dirty ? 'Save group order' : 'No changes to save'),
                ),
              ),
            ),
          ])),
    ),
  );
}
