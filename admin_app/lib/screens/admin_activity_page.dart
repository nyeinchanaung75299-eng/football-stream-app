import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/myanmar_time.dart';

class AdminActivityPage extends StatefulWidget {
  const AdminActivityPage({super.key});

  @override
  State<AdminActivityPage> createState() => _AdminActivityPageState();
}

class _AdminActivityPageState extends State<AdminActivityPage> {
  late Future<List<Map<String, dynamic>>> _items = _fetch();

  Future<List<Map<String, dynamic>>> _fetch() => Supabase.instance.client
      .from('admin_activity_history')
      .select('action,object_id,created_at')
      .order('created_at', ascending: false)
      .order('id', ascending: false)
      .limit(100)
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
        body: FutureBuilder<List<Map<String, dynamic>>>(
          future: _items,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snapshot.hasError) {
              return Center(
                  child: TextButton(
                onPressed: _refresh,
                child: const Text('Could not load activity. Retry'),
              ));
            }
            final items = snapshot.data ?? const [];
            if (items.isEmpty) {
              return const Center(
                  child: Text('No Admin activity recorded yet.'));
            }
            return ListView.builder(
              itemCount: items.length,
              itemBuilder: (context, index) {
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
            );
          },
        ),
      );
}
