import 'package:flutter/material.dart';
import '../widgets/admin_feedback.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/myanmar_time.dart';

class ActiveViewersPage extends StatefulWidget {
  const ActiveViewersPage({super.key});

  @override
  State<ActiveViewersPage> createState() => _ActiveViewersPageState();
}

int _viewerCount(Object? value) {
  final parsed = switch (value) {
    num v => v.toInt(),
    String v => int.tryParse(v.trim()),
    _ => null,
  };
  return parsed == null || parsed < 0 ? 0 : parsed;
}

class _ActiveViewersPageState extends State<ActiveViewersPage> {
  late Future<Map<String, dynamic>> _report = _load();

  Future<Map<String, dynamic>> _load() async {
    final result = await Supabase.instance.client
        .rpc('viewer_activity_report')
        .timeout(const Duration(seconds: 12));
    return result is Map ? Map<String, dynamic>.from(result) : <String, dynamic>{};
  }

  bool _refreshing = false;
  int _versionsShown = 10; // A3-40 client pagination
  void _refresh() {
    if (_refreshing) return;
    _refreshing = true;
    final next = _load();
    setState(() => _report = next);
    next.whenComplete(() => _refreshing = false).ignore();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final format = NumberFormat.decimalPattern('en_US');
    return Scaffold(
      appBar: AppBar(
        title: const Text('Active Viewers'),
        actions: [
          IconButton(
            tooltip: 'Refresh activity',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: AdminMaxWidth(child: FutureBuilder<Map<String, dynamic>>(
        future: _report,
        builder: (context, snapshot) {
          if (!snapshot.hasData && !snapshot.hasError) {
            return const Center(child: CircularProgressIndicator());
          }
          final report = snapshot.data;
          if (report == null) {
            return AdminErrorPanel(
              message: 'Viewer activity is unavailable. Check your connection and retry.',
              onRetry: _refresh,
              retryLabel: 'Retry loading activity',
            );
          }
          final total = _viewerCount(report['month']);
          final lastSeen =
              DateTime.tryParse(report['last_seen_at']?.toString() ?? '');
          final versions = (report['versions'] as List? ?? const []).whereType<Map>();
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (snapshot.connectionState == ConnectionState.waiting ||
                      snapshot.hasError)
                    const LinearProgressIndicator(),
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(colors: [
                        colors.primaryContainer,
                        colors.surfaceContainerHigh,
                      ]),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: colors.outlineVariant),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.groups_rounded,
                            color: colors.onPrimaryContainer),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 22,
                          runSpacing: 12,
                          children: [
                            for (final (label, key) in [
                              ('Today', 'day'),
                              ('7 days', 'week'),
                              ('30 days', 'month'),
                            ])
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(format.format(_viewerCount(report[key])),
                                      style: theme.textTheme.headlineSmall
                                          ?.copyWith(
                                              fontWeight: FontWeight.w800)),
                                  Text(label),
                                ],
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(lastSeen == null
                            ? 'No activity recorded'
                            : 'Last active · ${DateFormat('d MMM, h:mm a', 'en_US').format(myanmarTime(lastSeen))} MMT'),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text('Viewer versions', style: theme.textTheme.titleLarge),
                  Text('Active installations in the last 30 days',
                      style: theme.textTheme.bodySmall),
                  const SizedBox(height: 8),
                  if (versions.isEmpty)
                    const Text('No active installations yet.'),
                  for (final row in versions.take(_versionsShown))
                    Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                    child: Text(
                                  row['version']?.toString() ?? 'Unknown',
                                  style: theme.textTheme.titleMedium,
                                )),
                                Text(
                                    '${format.format(_viewerCount(row['count']))} · ${total == 0 ? '0.0' : (_viewerCount(row['count']) * 100 / total).toStringAsFixed(1)}%'),
                              ],
                            ),
                            const SizedBox(height: 8),
                            LinearProgressIndicator(
                              value: total == 0
                                  ? 0
                                  : (_viewerCount(row['count']) / total)
                                      .clamp(0.0, 1.0)
                                      .toDouble(),
                              borderRadius: BorderRadius.circular(6),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (versions.length > _versionsShown)
                    TextButton(
                      onPressed: () => setState(() => _versionsShown += 10),
                      child: Text(
                          'Show more versions (${versions.length - _versionsShown} remaining)'),
                    ),
                ],
              ),
            ),
          );
        },
      )),
    );
  }
}
