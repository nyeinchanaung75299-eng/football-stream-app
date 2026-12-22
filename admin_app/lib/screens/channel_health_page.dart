import 'dart:async';

import '../services/myanmar_time.dart';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/error_logging.dart';
import '../services/function_gateway.dart';
import '../services/channel_reachability.dart';
import 'channel_reports_page.dart';
import 'channel_playback_test_page.dart';
import 'channels_page.dart';
import '../widgets/admin_feedback.dart';

/// Admin-only TV channel diagnostics. Loads reachability metadata without
/// touching private URLs, playback tokens, referers, or DRM credentials.
class ChannelHealthPage extends StatefulWidget {
  const ChannelHealthPage({super.key, this.embedded = false});
  final bool embedded;
  @override
  State<ChannelHealthPage> createState() => _ChannelHealthPageState();
}

class _ChannelHealthPageState extends State<ChannelHealthPage> {
  final search = TextEditingController();
  String selectedStatus = 'all';
  String? checkingChannel;
  bool scanningAll = false;
  Map<String,dynamic> job = const {};
  Timer? jobTimer;
  bool polling = false;
  int scanChecked = 0;
  int scanTotal = 0;
  int scanErrors = 0;
  late Future<List<Map<String, dynamic>>> rows = _load();
  Object? _derivedKey;
  Map<String, int> _counts = const {};
  List<Map<String, dynamic>> _filtered = const [];
  bool _truncated = false;

  @override
  void initState() {
    super.initState();
    _pollJob();
  }

  @override
  void dispose() {
    jobTimer?.cancel();
    search.dispose();
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _load() async {
    _truncated = false; // A2-14: never carry a stale truncation flag
    final db = Supabase.instance.client;
    Future<List<Map<String, dynamic>>> allRows(
      String table,
      String columns,
    ) async {
      final result = <Map<String, dynamic>>[];
      for (var offset = 0; offset < 10000; offset += 500) {
        final page = await db
            .from(table)
            .select(columns)
            .order('id')
            .range(offset, offset + 499)
            .timeout(const Duration(seconds: 15));
        result.addAll(List<Map<String, dynamic>>.from(page));
        if (page.length < 500) return result;
        if (offset + 500 >= 10000) _truncated = true; // A3-12 cap actually hit
      }
      return result;
    }

    // Parallel load (A-44), bounded paging.
    final both = await Future.wait([
      allRows('channels', 'id,name,category,is_active'),
      allRows(
        'channel_lines',
        'id,channel_id,label,stream_type,is_active,configuration_status,health_status,health_latency_ms,health_http_status,last_checked_at,manifest_status,segment_status,drm_status,playback_status,playback_device,last_playback_checked_at,health_detail,telegram_probe_status,telegram_probe_http_status,telegram_probe_checked_at',
      ),
    ]);
    final channels = both[0];
    final lines = both[1];
    final byChannel = <String, List<Map<String, dynamic>>>{};
    for (final line in lines) {
      final id = line['channel_id']?.toString() ?? '';
      byChannel.putIfAbsent(id, () => []).add(Map<String, dynamic>.from(line));
    }
    return [
      for (final c in channels)
        _summarize(
          Map<String, dynamic>.from(c),
          byChannel[c['id']?.toString()] ?? const [],
        ),
    ];
  }

  Map<String, dynamic> _summarize(
    Map<String, dynamic> channel,
    List<Map<String, dynamic>> lines,
  ) {
    final result = assessChannelReachability(lines);
    return {
      ...channel,
      'status': result.status,
      'line_count': result.activeLines,
      'latency_ms': result.maxLatencyMs,
      'checked_at': result.checkedAt,
      'reachable_lines': result.reachableLines,
      'failed_lines': result.failedLines,
      'lines': lines.where((line) => line['is_active'] == true).toList(),
    };
  }

  void _refresh() {
    if (mounted) setState(() => rows = _load());
  }

  bool get activeJob => ['running','paused'].contains(job['status']);
  Future<void> _pollJob() async {
    if (polling) return;
    polling=true;
    try {
      final data=await FunctionGateway.invoke('stream-health',body:const {'action':'job_status'});
      if (!mounted) return;
      final rawJob = data is Map ? data['job'] : null;
      final next = rawJob is Map
          ? Map<String, dynamic>.from(rawJob)
          : <String, dynamic>{};
      final wasActive = activeJob;
      _jobStatusFailed = false;
      setState(() {job=next;scanningAll=job['status']=='running';scanChecked=(job['checked'] as num?)?.toInt() ?? 0;
        scanTotal=(job['total'] as num?)?.toInt() ?? 0;scanErrors=(job['failed'] as num?)?.toInt() ?? 0;});
      // A-07: progress comes from the job payload; reload rows once when
      // the job finishes, not on every checked-count change.
      if (wasActive && !activeJob) _refresh();
    } catch (error, stack) {
      logCaughtError('channel health job poll', error, stack);
      // A2-14: show poll failure even with stale job state on screen.
      if (mounted) setState(() => _jobStatusFailed = true);
    }
    finally {
      polling=false;
      if (mounted && activeJob) {jobTimer?.cancel();jobTimer=Timer(const Duration(seconds:12),_pollJob);}
    }
  }
  bool _jobBusy = false;
  bool _jobStatusFailed = false;
  Future<void> _jobAction(String action,{String mode='all'}) async {
    if (_jobBusy) return;
    if (action == 'start_job' || action == 'cancel_job') {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(action == 'start_job' ? 'Start channel scan?' : 'Cancel scan?'),
          content: Text(action == 'start_job'
              ? 'This checks stream lines on the server and can take a while.'
              : 'The running scan will stop.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Back')),
            FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Confirm')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    _jobBusy = true;
    if (mounted) setState(() {});
    try {
      await FunctionGateway.invoke('stream-health',body:{'action':action,'mode':mode,if(action!='start_job'&&job['id']!=null)'job_id':job['id']});
      await _pollJob();
    } catch (error) {
      // Request may have executed before a route timeout: reconcile with
      // job_status before reporting failure; show real error detail.
      await _pollJob();
      if (!mounted) return;
      final reconciled = action == 'start_job' || action == 'resume_job'
          ? activeJob
          : action == 'pause_job'
              ? job['status'] == 'paused'
              : !activeJob && job.isNotEmpty;
      if (reconciled) {
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
            const SnackBar(content: Text('Scan state updated.')));
      } else {
        showAdminError(context,
            'Could not update the scan. Check connection (VPN/route) and retry.',
            error);
      }
    } finally {
      _jobBusy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _check(Map<String, dynamic> channel) async {
    if (checkingChannel != null || scanningAll) return;
    final id = channel['id'].toString();
    setState(() => checkingChannel = id);
    try {
      await FunctionGateway.invoke(
        'stream-health',
        body: {'channel_id': id},
      ).timeout(const Duration(seconds: 40));
      _refresh();
    } catch (error, stack) {
      logCaughtError('channel health page', error, stack);
      if (mounted)
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
          const SnackBar(
            content: Text('Channel health check failed. Please retry.'),
          ),
      );
    } finally {
      if (mounted) setState(() => checkingChannel = null);
    }
  }

  Color _statusColor(BuildContext context, String status) => switch (status) {
    'reachable' => Colors.green,
    'stale' => Colors.blueGrey,
    'slow' => Colors.orange,
    'partial' => Colors.orange,
    'failed' => Theme.of(context).colorScheme.error,
    _ => Theme.of(context).colorScheme.onSurfaceVariant,
  };

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: widget.embedded
        ? null
        : AppBar(
            title: const Text('All TV Channel Health'),
            actions: [
              IconButton(
                tooltip: 'Viewer reports',
                icon: const Icon(Icons.flag_outlined),
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const ChannelReportsPage(),
                  ),
                ),
              ),
      IconButton(
        tooltip: 'Refresh all health metadata',
        onPressed: _refresh,
        icon: const Icon(Icons.refresh_rounded),
      ),
            ],
          ),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: rows,
      builder: (context, snapshot) {
        if (snapshot.hasError && !snapshot.hasData) {
          return AdminErrorPanel(
            message: 'Could not load channel health. Check your connection and retry.',
            onRetry: _refresh,
            retryLabel: 'Retry channel health',
          );
        }
        if (!snapshot.hasData)
          return const Center(child: CircularProgressIndicator());
        final data = snapshot.data!;
        // Memoize counts/filter per (data, query, status) (A-70).
        final derivedKey = (
          identityHashCode(data),
          search.text,
          selectedStatus,
        );
        if (_derivedKey != derivedKey) {
          _derivedKey = derivedKey;
          final counts = <String, int>{};
          for (final c in data) {
            final status = c['status'].toString();
            counts[status] = (counts[status] ?? 0) + 1;
          }
          _counts = counts;
          final query = search.text.trim().toLowerCase();
          _filtered = data.where((c) {
            final text = '${c['name']} ${c['category']}'.toLowerCase();
            return text.contains(query) &&
                (selectedStatus == 'all' ||
                    c['status'] == selectedStatus ||
                    selectedStatus == 'drm' &&
                        (c['lines'] as List).any(
                          (line) =>
                              line['configuration_status'] == 'requires_drm',
                        ) ||
                    selectedStatus == 'verified' &&
                        (c['lines'] as List).any(
                          (line) => line['playback_status'] == 'verified',
                        ));
          }).toList();
        }
        final counts = _counts;
        final filtered = _filtered;
        return AdminMaxWidth(
          child: Column(
            children: [
          if (snapshot.connectionState == ConnectionState.waiting ||
              snapshot.hasError)
            const LinearProgressIndicator(),
              if (widget.embedded)
                Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 6, 0),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Channel Health',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                      ),
                      IconButton(
                        tooltip: 'Viewer reports',
                        icon: const Icon(Icons.flag_outlined),
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const ChannelReportsPage(),
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: scanningAll ? null : _refresh,
                        tooltip: 'Refresh results',
                        icon: const Icon(Icons.refresh_rounded),
                      ),
                    ],
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
            child: Text(
              '${data.length} channels • ${counts['reachable'] ?? 0} reachable • ${counts['partial'] ?? 0} partial • ${counts['failed'] ?? 0} media check failed • ${counts['stale'] ?? 0} stale',
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
          if (_truncated)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                  child: Text(
                    'Catalog is large: showing first 10,000 rows. Search/filter to narrow.',
                    style: TextStyle(fontSize: 12),
                  ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 5, 14, 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton.icon(
                      onPressed: activeJob || _jobBusy
                          ? null
                          : () => _jobAction('start_job'),
                      icon: _jobBusy
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.fact_check_rounded),
                      label: Text(
                        _jobBusy
                            ? 'Updating scan…'
                            : scanningAll
                      ? 'Checking $scanChecked / $scanTotal'
                            : 'Check all ${data.length} channels',
                      ),
                    ),
                    if ((counts['stale'] ?? 0) > 0)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Stale = not checked in the last 2 hours. '
                          'Tap Check all to start a fresh scan.',
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    if (_jobStatusFailed && !activeJob)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'Could not load scan status — connection/route issue. '
                          'Pull to refresh or tap Check all.',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    if (!activeJob)
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed: _jobBusy
                                ? null
                                : () => _jobAction('start_job', mode: 'failed'),
                            child: const Text('Recheck Failed'),
                          ),
                          TextButton(
                            onPressed: _jobBusy
                                ? null
                                : () => _jobAction(
                                    'start_job',
                                    mode: 'unverified',
                                  ),
                            child: const Text('Check Unverified'),
                          ),
                        ],
                ),
                if (activeJob) ...[
                      Row(
                        children: [
                          TextButton(
                            onPressed: _jobBusy
                                ? null
                                : () => _jobAction(
                                    scanningAll ? 'pause_job' : 'resume_job',
                                  ),
                            child: Text(scanningAll ? 'Pause' : 'Resume'),
                          ),
                          TextButton(
                            onPressed: _jobBusy
                                ? null
                                : () => _jobAction('cancel_job'),
                            child: const Text('Cancel scan'),
                          ),
                        ],
                      ),
                  const SizedBox(height: 7),
                  LinearProgressIndicator(
                    value: scanTotal <= 0
                        ? null
                        : (scanChecked / scanTotal).clamp(0.0, 1.0),
                    minHeight: 5,
                  ),
                  const SizedBox(height: 4),
                      Text(
                        '${scanChecked.clamp(0, scanTotal < 0 ? 0 : scanTotal)} / ${scanTotal < 0 ? 0 : scanTotal} lines checked • ${scanErrors < 0 ? 0 : scanErrors} failed • Continues when this page is closed',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                controller: search,
                onChanged: (_) => setState(() {}),
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded),
                  hintText: 'Search TV channels',
                  border: const OutlineInputBorder(),
                  suffixIcon: search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close),
                                  onPressed: () =>
                                      setState(() => search.clear()),
                                ),
                        ),
                        ),
                ),
              const SizedBox(width: 8),
              DropdownButton<String>(
                value: selectedStatus,
                items: const [
                  DropdownMenuItem(value: 'all', child: Text('All')),
                        DropdownMenuItem(
                          value: 'reachable',
                          child: Text('Reachable'),
                        ),
                DropdownMenuItem(value: 'stale', child: Text('Stale')),
                  DropdownMenuItem(value: 'slow', child: Text('Slow')),
                        DropdownMenuItem(
                          value: 'failed',
                          child: Text('Server check failed'),
                        ),
                        DropdownMenuItem(
                          value: 'partial',
                          child: Text('Partial'),
                        ),
                        DropdownMenuItem(
                          value: 'unknown',
                          child: Text('Unknown'),
                        ),
                        DropdownMenuItem(
                          value: 'drm',
                          child: Text('Needs DRM'),
                        ),
                        DropdownMenuItem(
                          value: 'verified',
                          child: Text('Video verified'),
                        ),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => selectedStatus = value);
                  // The separate CHECK ALL button starts an explicit scan.
                },
              ),
                  ],
                ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Semantics(
                liveRegion: true,
                child: Text(
                  '${filtered.length} of ${data.length} channels shown',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ),
          if (filtered.isEmpty)
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'No channels match the current search or filter.',
                        ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: () => setState(() {
                  search.clear();
                  selectedStatus = 'all';
                }),
                child: const Text('Clear search and filters'),
              ),
                      ],
                    ),
                  ),
                )
          else
                Expanded(
                  child: RefreshIndicator(
            onRefresh: () async {
              final next = _load();
              setState(() => rows = next);
              await next;
            },
            child: ListView.builder(
              physics: const AlwaysScrollableScrollPhysics(),
              itemCount: filtered.length,
              itemBuilder: (context, index) {
                final channel = filtered[index];
                final id = channel['id'].toString();
                final status = channel['status'].toString();
                final videoVerified = (channel['lines'] as List).any(
                  (line) => line['playback_status'] == 'verified',
                );
                final statusLabel = status == 'failed'
                    ? (videoVerified
                        ? 'SERVER CHECK FAILED • DEVICE VIDEO VERIFIED'
                        : 'SERVER CHECK FAILED • VIDEO NOT VERIFIED')
                    : status.toUpperCase();
                final checked = channel['checked_at'] as DateTime?;
                        final detail = checked == null
                            ? 'Not checked'
                    : myanmarLabel(checked);
                return Card(
                  margin: const EdgeInsets.fromLTRB(12, 3, 12, 3),
                  child: ExpansionTile(
                            leading: Icon(
                              Icons.health_and_safety_rounded,
                              color: _statusColor(context, status),
                            ),
                            title: Text(
                              channel['name']?.toString() ?? 'Channel',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                    subtitle: Text(
                      'ID ${id.length > 8 ? id.substring(0, 8) : id} • ${channel['reachable_lines']}/${channel['line_count']} reachable • ${channel['failed_lines']} media check failed\n$statusLabel • $detail',
                    ),
                    children: [
                              for (final line
                                  in (channel['lines'] as List)
                                      .cast<Map<String, dynamic>>())
                        ListTile(
                          dense: true,
                                  title: Text(
                                    '${line['label'] ?? 'Line'} • ${line['stream_type'] ?? ''}'
                                    '${line['configuration_status'] == 'requires_drm' ? ' • Needs DRM configuration' : ''}',
                                  ),
                          subtitle: Text(
                            'Link: ${line['is_active'] == true ? 'SAVED' : 'DISABLED'}'
                            ' • HTTP: ${line['last_checked_at'] == null ? 'NOT TESTED' : (line['health_http_status'] == null ? 'NO RESPONSE' : line['health_http_status'])}'
                            '\nMedia check: ${line['health_status'] ?? 'unknown'}'
                            '\nBot HTTP probe: ${line['telegram_probe_status'] ?? 'unknown'}'
                            ' (HTTP ${line['telegram_probe_http_status'] ?? '—'})'
                            '\nManifest: ${line['manifest_status'] ?? 'not_tested'}'
                            ' • Segment: ${line['segment_status'] ?? 'not_tested'}'
                            '\nVideo: ${line['playback_status'] == 'verified' ? 'DECODE VERIFIED' : line['playback_status'] == 'failed' ? 'FAILED ON DEVICE' : 'NOT VERIFIED'}'
                            '${line['playback_device']==null?'':' • ${line['playback_device']}'}'
                            '\n${line['last_checked_at'] == null ? 'HTTP not checked' : myanmarLabel(DateTime.tryParse(line['last_checked_at'].toString()) ?? DateTime.now())}'
                            '\nA failed server HTTP probe does not prove device video failed.'
                          ),
                          trailing: IconButton(tooltip:line['configuration_status']=='requires_drm'?'Configure DRM':'Test Video',
                            icon:Icon(line['configuration_status']=='requires_drm'?Icons.settings:Icons.play_circle_outline),
                            onPressed:()async{
                              await Navigator.of(context).push(MaterialPageRoute<void>(builder:(_)=>line['configuration_status']=='requires_drm'
                                ? ChannelsPage(initialQuery:channel['name'].toString())
                                : ChannelPlaybackTestPage(lineId:line['id'].toString(),channelId:id)));
                              _refresh();
                            }),
                        ),
                    ],
                    trailing: OutlinedButton(
                      onPressed: checkingChannel == null && !scanningAll &&
                              (channel['line_count'] as int) > 0
                          ? () => _check(channel) : null,
                      child: checkingChannel == id
                          ? const SizedBox(width: 16, height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2))
                          : const Text('Check'),
                    ),
                  ),
                );
              },
            ),
          )),
        ]));
      },
    ),
  );
}
