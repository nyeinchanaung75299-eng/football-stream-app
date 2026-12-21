import 'package:flutter/material.dart';
import '../services/myanmar_time.dart';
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
      .select('id,created_at,channels(name),channel_lines(label)')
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
      // T3-28: aggregate by line so the most-reported line is visible;
      // label truncation instead of implying a total.
      final counts = <String, int>{};
      for (final row in rows) {
        final channel = row['channels'] is Map ? row['channels'] as Map : null;
        final line = row['channel_lines'] is Map ? row['channel_lines'] as Map : null;
        final key = '${channel?['name'] ?? 'Channel'} • ${line?['label'] ?? 'Line'}';
        counts[key] = (counts[key] ?? 0) + 1;
      }
      final top = counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return Column(children: [
        if (snapshot.connectionState == ConnectionState.waiting || snapshot.hasError)
          const LinearProgressIndicator(),
        ListTile(
          leading: const Icon(Icons.leaderboard_outlined),
          title: Text('Most reported: ${top.first.key} (${top.first.value}×)'),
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
          subtitle: Text('${line?['label'] ?? 'Line'} • ${at == null ? '' : myanmarLabel(at)}'));
      }))),
      ]);
    })),
  );
}
