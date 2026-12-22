import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../admin_settings.dart';
import '../widgets/admin_feedback.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class ChannelReportsPage extends StatefulWidget {
  const ChannelReportsPage({super.key});
  @override
  State<ChannelReportsPage> createState() => _ChannelReportsPageState();
}

class _ChannelReportsPageState extends State<ChannelReportsPage> {
  int _limit = 100; // A3-40 load-more instead of silent 100 cap
  late Future<List<Map<String, dynamic>>> reports = _load();
  Future<List<Map<String, dynamic>>> _load() async => List<Map<String, dynamic>>.from(
    await Supabase.instance.client.from('nca_viewer_reports')
      .select('id,created_at,channel_id,line_id,channels(name),channel_lines(label)')
      .order('created_at', ascending: false).limit(_limit)
      .timeout(const Duration(seconds: 15)));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Viewer line reports'), actions: [
      IconButton(tooltip: 'Refresh reports', onPressed: () => setState(() => reports = _load()),
        icon: const Icon(Icons.refresh_rounded)),
    ]),
    body: AdminMaxWidth(child: FutureBuilder<List<Map<String, dynamic>>>(future: reports, builder: (context, snapshot) {
      if (snapshot.hasError && !snapshot.hasData) return AdminErrorPanel(
        message: 'Could not load viewer line reports. Check your connection and retry.',
        onRetry: () => setState(() => reports = _load()),
        retryLabel: 'Retry loading reports');
      if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
      final rows = snapshot.data!;
      if (rows.isEmpty) return const Center(child: Text('No line reports yet.'));
      // A-17: aggregate by line id (same-label lines stay separate),
      // stable tie-break, and label it as the latest-N sample it is.
      final counts = <String, int>{};
      final labels = <String, String>{};
      for (final row in rows) {
        final channel = row['channels'] is Map ? row['channels'] as Map : null;
        final line = row['channel_lines'] is Map ? row['channel_lines'] as Map : null;
        final key = '${row['line_id'] ?? ''}';
        labels[key] =
            '${channel?['name'] ?? 'Channel'} • ${line?['label'] ?? 'Line'}';
        counts[key] = (counts[key] ?? 0) + 1;
      }
      final top = counts.entries.toList()
        ..sort((a, b) {
          final byCount = b.value.compareTo(a.value);
          return byCount != 0
              ? byCount
              : (labels[a.key] ?? '').compareTo(labels[b.key] ?? '');
        });
      return Column(children: [
        if (snapshot.connectionState == ConnectionState.waiting || snapshot.hasError)
          const LinearProgressIndicator(),
        ListTile(
          leading: const Icon(Icons.leaderboard_outlined),
          title: Text(
              'Most reported in latest ${rows.length}: ${labels[top.first.key]} (${top.first.value}×)'),
          subtitle: Text(rows.length >= _limit
              ? 'Showing latest $_limit reports (more may exist)'
              : '${rows.length} report(s)'),
        ),
        const Divider(height: 1),
        Expanded(child: RefreshIndicator(
        onRefresh: () async { setState(() => reports = _load()); await reports; },
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          itemCount: rows.length + (rows.length >= _limit ? 1 : 0), itemBuilder: (_, i) {
        if (i >= rows.length) return TextButton(onPressed: () => setState(() { _limit += 100; reports = _load(); }), child: const Text('Load more reports'));

        final row = rows[i];
        final channel = row['channels'] is Map ? row['channels'] as Map : null;
        final line = row['channel_lines'] is Map ? row['channel_lines'] as Map : null;
        final at = DateTime.tryParse(row['created_at'].toString());
        return ListTile(leading: const Icon(Icons.flag_outlined),
          title: Text(channel?['name']?.toString() ?? 'Channel'),
          // Myanmar time (UTC+6:30) via myanmarLabel, not device-local.
          subtitle: Text('${line?['label'] ?? 'Line'} • ${at == null ? '' : DateFormat('dd MMM • h:mm a').format(AdminSettings.instance.displayTime(at)) + AdminSettings.instance.zoneSuffix}'));
      }))),
      ]);
    })),
  );
}
