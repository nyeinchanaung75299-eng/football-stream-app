import 'package:flutter/material.dart';
import '../widgets/admin_feedback.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../admin_settings.dart';

class AdminActivityPage extends StatefulWidget {
  const AdminActivityPage({super.key});

  @override
  State<AdminActivityPage> createState() => _AdminActivityPageState();
}

class _AdminActivityPageState extends State<AdminActivityPage> {
  static const _pageSize = 100;
  List<Map<String, dynamic>> _rows = const [];
  bool _loading = true;
  bool _hasMore = true;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  // A-23: range pagination (never re-read from the start) and the
  // actor column, so "who changed what" is actually shown.
  Future<void> _load({bool reset = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final offset = reset ? 0 : _rows.length;
      final page = await Supabase.instance.client
          .from('admin_activity_history')
          .select('actor_id,action,object_id,created_at')
          .order('created_at', ascending: false)
          .order('id', ascending: false)
          .range(offset, offset + _pageSize - 1)
          .timeout(const Duration(seconds: 12));
      if (!mounted) return;
      setState(() {
        _rows = reset
            ? List<Map<String, dynamic>>.from(page)
            : [..._rows, ...List<Map<String, dynamic>>.from(page)];
        _hasMore = page.length >= _pageSize;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error;
        _loading = false;
      });
    }
  }

  void _refresh() => _load(reset: true);

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Admin Activity'),
          actions: [
            IconButton(
                tooltip: 'Refresh activity',
                onPressed: _refresh,
                icon: const Icon(Icons.refresh)),
          ],
        ),
        body: AdminMaxWidth(child: Builder(builder: (context) {
          if (_loading && _rows.isEmpty) {
            return const Center(child: CircularProgressIndicator());
          }
          if (_error != null && _rows.isEmpty) {
            return AdminErrorPanel(
              message:
                  'Could not load Admin activity. Check your connection and retry.',
              onRetry: _refresh,
              retryLabel: 'Retry loading activity',
            );
          }
          if (_rows.isEmpty) {
            return const Center(
                child: Text('No Admin activity recorded yet.'));
          }
          return Column(children: [
            if (_loading || _error != null)
              const LinearProgressIndicator(),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () => _load(reset: true),
                child: ValueListenableBuilder<String>(
                  valueListenable: AdminSettings.instance.timeZone,
                  builder: (_, __, ___) => ListView.builder(
                    physics: const AlwaysScrollableScrollPhysics(),
                    itemCount: _rows.length + (_hasMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= _rows.length) {
                        return TextButton(
                          onPressed: _loading ? null : () => _load(),
                          child: const Text('Load more activity'),
                        );
                      }
                      final item = _rows[index];
                      final timestamp =
                          DateTime.tryParse('${item['created_at'] ?? ''}');
                      final settings = AdminSettings.instance;
                      final when = timestamp == null
                          ? ''
                          : DateFormat('dd MMM \u2022 h:mm a')
                                  .format(settings.displayTime(timestamp)) +
                              settings.zoneSuffix;
                      final actor = '${item['actor_id'] ?? ''}'.trim();
                      final objectId = '${item['object_id'] ?? ''}'.trim();
                      return ListTile(
                        leading: const Icon(Icons.history),
                        title: Text('${item['action'] ?? 'Activity'}'),
                        subtitle: Text([
                          if (actor.isNotEmpty)
                            'By admin ${actor.length > 8 ? actor.substring(0, 8) : actor}',
                          objectId.isEmpty ? '\u2014' : objectId,
                          when,
                        ].where((e) => e.isNotEmpty).join('\n')),
                        isThreeLine: true,
                      );
                    },
                  ),
                ),
              ),
            ),
          ]);
        })),
      );
}
