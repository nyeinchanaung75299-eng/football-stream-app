import 'package:flutter/material.dart';
import '../widgets/admin_feedback.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/myanmar_time.dart';

class AdminActivityPage extends StatefulWidget {
  const AdminActivityPage({super.key});

  @override
  State<AdminActivityPage> createState() => _AdminActivityPageState();
}

class _AdminActivityPageState extends State<AdminActivityPage> {
  int _limit = 100; // A3-40 load-more instead of silent 100 cap
  late Future<List<Map<String, dynamic>>> _items = _fetch();

  Future<List<Map<String, dynamic>>> _fetch() => Supabase.instance.client
      .from('admin_activity_history')
      .select('action,object_id,created_at')
      .order('created_at', ascending: false)
      .order('id', ascending: false)
      .limit(_limit)
      .timeout(const Duration(seconds: 12));

  void _refresh() => setState(() => _items = _fetch());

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
        body: AdminMaxWidth(child: FutureBuilder<List<Map<String, dynamic>>>(
          future: _items,
          builder: (context, snapshot) {
            if (!snapshot.hasData && !snapshot.hasError) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError && !snapshot.hasData) {
              return AdminErrorPanel(
                message: 'Could not load Admin activity. Check your connection and retry.',
                onRetry: _refresh,
                retryLabel: 'Retry loading activity',
              );
            }
            final items = snapshot.data ?? const [];
            if (items.isEmpty) {
              return const Center(
                  child: Text('No Admin activity recorded yet.'));
            }
            return Column(children: [
              if (snapshot.connectionState == ConnectionState.waiting ||
                  snapshot.hasError)
                const LinearProgressIndicator(),
              Expanded(child: RefreshIndicator(
              onRefresh: () async { _refresh(); await _items; },
              child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: items.length + (items.length >= _limit ? 1 : 0),
              itemBuilder: (context, index) {
                if (index >= items.length) {
                  return TextButton(
                    onPressed: () => setState(() { _limit += 100; _items = _fetch(); }),
                    child: const Text('Load more activity'));
                }
                final item = items[index];
                final timestamp =
                    DateTime.tryParse(item['created_at'].toString());
                final when = timestamp == null
                    ? ''
                    : DateFormat('dd MMM • h:mm a')
                            .format(myanmarTime(timestamp)) +
                        ' MMT';
                return ListTile(
                  leading: const Icon(Icons.history),
                  title: Text(item['action'].toString()),
                  subtitle: Text(item['object_id'].toString() + '\n' + when),
                  isThreeLine: true,
                );
              },
            ))),
            ]);
          },
        )),
      );
}
