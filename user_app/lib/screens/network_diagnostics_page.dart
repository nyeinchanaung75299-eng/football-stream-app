import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../error_logging.dart';
import '../playback_routes.dart';
import '../app_update_service.dart';
import '../network_endpoints.dart';
import '../football_english.dart';
import '../viewer_connectivity.dart';
import '../viewer_language.dart';

String? diagnosticMatchId(List current, List mirror) {
  for (final rows in [current, mirror]) {
    for (final row in rows.whereType<Map>()) {
      final id = row['id']?.toString().trim() ?? '';
      final count = int.tryParse(row['stream_count'].toString()) ?? 0;
      if (count > 0 && RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(id)) return id;
    }
  }
  return null;
}

/// V39: strip URLs, hosts, and token-looking values from error text
/// shown in the UI (the copy-report path already only kept HTTP/ms).
String sanitiseDiagnosticText(String raw) {
  var text = raw
      .replaceAll(RegExp(r'https?://\S+'), '[link]')
      .replaceAll(
        RegExp(r'\b(?:[a-z0-9-]+\.)+(?:com|net|org|io|app|dev|ci|cc|tv|me|us)\b',
            caseSensitive: false),
        '[host]',
      )
      .replaceAll(RegExp(r'\b[A-Za-z0-9_-]{24,}\b'), '[token]')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return text.length <= 110 ? text : '${text.substring(0, 107)}...';
}


class NetworkDiagnosticsPage extends StatefulWidget {
  const NetworkDiagnosticsPage({super.key});

  @override
  State<NetworkDiagnosticsPage> createState() => _NetworkDiagnosticsPageState();
}

class _NetworkDiagnosticsPageState extends State<NetworkDiagnosticsPage> {
  static const _socoUrl = socoDirectBase;
  // V1/V11: independent/Cloudflare first, Vercel last.
  List<String> get _publicApiUrls => [
    cloudflarePublicBase,
    independentPublicBase,
    cloudflarePublicBaseAlt,
    vercelBackupBase,
  ];
  static const _mirrorUrl = '$rawFeedBase/matches.json';
  Uri _mirrorMatchesUri() =>
      kIsWeb ? Uri.base.resolve('matches.json') : Uri.parse(_mirrorUrl);

  bool _running = false;
  final List<_DiagResult> _results = [];
  // V11: probes are user-initiated only; opening this page must not spend
  // Vercel invocations or stream bandwidth. Generation cancels on dispose.
  int _generation = 0;
  int _activeGeneration = -1;
  final Set<http.Client> _activeClients = {};

  @override
  void dispose() {
    _generation++;
    // V2-33: closing clients cancels in-flight probes (incl. Vercel).
    for (final client in _activeClients.toList()) {
      client.close();
    }
    _activeClients.clear();
    super.dispose();
  }

  bool get _cancelled => _activeGeneration != _generation;

  Future<void> _run() async {
    if (_running) return;
    final generation = ++_generation;
    _activeGeneration = generation;
    setState(() {
      _running = true;
      _results.clear();
    });
    try {
      await Future.wait([_checkSupabase(), _checkSoco(), _checkStreams()])
          .timeout(const Duration(seconds: 25));
    } on TimeoutException {
      _generation++; // stop remaining probes after timeout
      for (final client in _activeClients.toList()) {
        client.close();
      }
      _activeClients.clear();
      if (mounted) {
        _add(const _DiagResult(
          title: 'Connection check',
          detail: 'Checks timed out on this connection.',
          status: _DiagStatus.warning,
        ));
      }
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  void _add(_DiagResult result) {
    if (!mounted || _activeGeneration != _generation) return;
    setState(() => _results.add(result));
  }

  Future<void> _checkSupabase() async {
    final started = DateTime.now();
    try {
      await Supabase.instance.client
          .from('matches')
          .select('id')
          .limit(1)
          .timeout(const Duration(seconds: 8));

      _add(
        _DiagResult(
          title: 'Supabase',
          detail:
              'Database connection OK • ${_ms(started)} ms',
          status: _DiagStatus.ok,
        ),
      );
    } on TimeoutException {
      _add(
        const _DiagResult(
          title: 'Supabase',
          detail:
              'Timed out. This network may be blocking or delaying the API.',
          status: _DiagStatus.fail,
        ),
      );
    } catch (e) {
      _add(
        _DiagResult(
          title: 'Supabase',
          detail: 'Connection failed: ${_shortError(e)}',
          status: _DiagStatus.fail,
        ),
      );
    }
  }

  Future<({List rows, String? base})> _checkPublicApi() async {
    Object? lastError;
    for (final base in _publicApiUrls) {
      final started = DateTime.now();
      if (_cancelled) break;
      final client = http.Client();
      _activeClients.add(client);
      try {
        final response = await client
            .get(
              Uri.parse('$base/matches'),
              headers: publicApiHeaders(base),
            )
            .timeout(const Duration(seconds: 5));

        if (response.statusCode >= 200 && response.statusCode < 300) {
          final decoded = jsonDecode(response.body);
          final rows = decoded is Map ? decoded['matches'] : decoded;
          if (rows is! List) throw const FormatException('Invalid match feed');
          _add(
            _DiagResult(
              title: base == vercelBackupBase ? 'Public API / Vercel' : 'Public API / Cloudflare',
              detail:
                  'API connection OK • HTTP ${response.statusCode} • ${_ms(started)} ms',
              status: _DiagStatus.ok,
            ),
          );
          return (rows: rows, base: base);
        }
        lastError = Exception('HTTP ${response.statusCode}');
      } catch (e) {
        lastError = e;
      } finally {
        _activeClients.remove(client);
        client.close();
      }
    }

    _add(
      _DiagResult(
        title: 'Public API',
        detail:
            'All API endpoints failed: ${_shortError(lastError ?? 'unavailable')}',
        status: _DiagStatus.fail,
      ),
    );
    return (rows: const [], base: null);
  }

  Future<List> _checkMirror() async {
    final started = DateTime.now();
    final client = http.Client();
    _activeClients.add(client);
    try {
      final response = await client
          .get(
            _mirrorMatchesUri(),
            headers: const {'Accept': 'application/json'},
          )
          .timeout(const Duration(seconds: 8));

      final okStatus = response.statusCode >= 200 && response.statusCode < 300;
      final decoded = okStatus ? jsonDecode(response.body) : null;
      final rows = decoded is Map ? decoded['matches'] : decoded;
      final ok = rows is List;
      var backupLines = 0;
      if (ok) {
        for (final raw in rows.whereType<Map>()) {
          final links = raw['stream_links'];
          if (links is List) backupLines += links.length;
        }
      }

      _add(
        _DiagResult(
          title: 'GitHub match mirror',
          detail: ok
              ? 'Mirror reachable • $backupLines direct backup line(s) • '
                    'HTTP ${response.statusCode} • ${_ms(started)} ms'
              : 'Mirror reached but feed is unavailable • HTTP ${response.statusCode}',
          status: ok ? _DiagStatus.ok : _DiagStatus.fail,
        ),
      );
      if (ok) return rows;
    } on TimeoutException {
      _add(
        const _DiagResult(
          title: 'GitHub match mirror',
          detail: 'Mirror timed out on this network.',
          status: _DiagStatus.fail,
        ),
      );
    } catch (e) {
      _add(
        _DiagResult(
          title: 'GitHub match mirror',
          detail: 'Mirror failed: ${_shortError(e)}',
          status: _DiagStatus.fail,
        ),
      );
    } finally {
      _activeClients.remove(client);
      client.close();
    }
    return const [];
  }

  Future<void> _checkSoco() async {
    if (_cancelled) return;
    final started = DateTime.now();
    final client = http.Client();
    _activeClients.add(client);
    try {
      // V39: range request only; do not download the full HTML page, and
      // label it direct-only (the app normally uses its API route, so a
      // direct failure does not mean Soco is down in the app).
      final request = http.Request('GET', Uri.parse(_socoUrl))
        ..headers['Accept'] = 'text/html,*/*'
        ..headers['Range'] = 'bytes=0-1024';
      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 8));
      await response.stream.drain<void>().timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );

      final ok = response.statusCode >= 200 && response.statusCode < 400;
      _add(
        _DiagResult(
          title: 'Soco source (direct)',
          detail: ok
              ? 'Direct connection OK • HTTP ${response.statusCode} • ${_ms(started)} ms'
              : 'Host reached but returned HTTP ${response.statusCode} • direct test only',
          status: ok ? _DiagStatus.ok : _DiagStatus.warning,
        ),
      );
    } on TimeoutException {
      _add(
        const _DiagResult(
          title: 'Soco source (direct)',
          detail: 'Timed out on this network.',
          status: _DiagStatus.fail,
        ),
      );
    } catch (e) {
      _add(
        _DiagResult(
          title: 'Soco source (direct)',
          detail: kIsWeb
              ? 'Browser could not fetch it directly. This can be CORS or network blocking.'
              : 'Direct connection failed: ${_shortError(e)}',
          status: kIsWeb ? _DiagStatus.warning : _DiagStatus.fail,
        ),
      );
    } finally {
      _activeClients.remove(client);
      client.close();
    }
  }

  Future<void> _checkStreams() async {
    // A mirror can contain a retired match. Use the current API's ID and
    // only associate mirror links that belong to that exact match.
    final publicApi = _checkPublicApi();
    final mirror = _checkMirror();
    final apiResult = await publicApi;
    final mirrorRows = await mirror;
    if (!mounted) return;
    final feeds = [apiResult.rows, mirrorRows];
    final matchId = diagnosticMatchId(feeds.first, feeds.last);
    final mirrorBackup = <Map<String, dynamic>>[];
    for (final row in feeds.last.whereType<Map>()) {
      if (row['id']?.toString() != matchId) continue;
      final links = row['stream_links'];
      if (links is! List) continue;
      for (final link in links.whereType<Map>()) {
        final uri = Uri.tryParse(link['stream_url']?.toString() ?? '');
        if (uri != null && (uri.scheme == 'https' || (!kIsWeb && uri.scheme == 'http'))) {
          mirrorBackup.add(Map<String, dynamic>.from(link));
        }
      }
      break;
    }
    if (matchId == null) {
      _add(
        const _DiagResult(
          title: 'Protected stream API',
          detail:
              'No active match with a configured stream is available to test.',
          status: _DiagStatus.warning,
        ),
      );
      return;
    }

    Object? lastError;
    // V3-12: reuse the winning base; Vercel is probed at most once and
    // only after every non-Vercel base has failed.
    final winning = apiResult.base;
    final streamBases = <String>[
      if (winning != null) winning,
      for (final base in _publicApiUrls)
        if (base != winning && base != vercelBackupBase) base,
      if (winning != vercelBackupBase) vercelBackupBase,
    ];
    for (final base in streamBases) {
      if (_cancelled) return;
      final api = http.Client();
      _activeClients.add(api);
      try {
        final response = await api
            .get(
              Uri.parse('$base/matches/$matchId/streams'),
              headers: publicApiHeaders(base),
            )
            .timeout(const Duration(seconds: 4));

        if (response.statusCode < 200 || response.statusCode >= 300) {
          lastError = Exception('HTTP ${response.statusCode}');
          continue;
        }

        final decoded = jsonDecode(response.body);
        final raw = decoded is Map ? decoded['streams'] : null;
        if (raw is! List || raw.isEmpty) {
          lastError = const FormatException(
            'No protected stream lines returned.',
          );
          continue;
        }

        final samples = raw
            .map((row) => Map<String, dynamic>.from(row as Map))
            .where(
              (row) => (row['stream_url'] ?? '').toString().trim().isNotEmpty,
            )
            .take(2)
            .toList();

        _add(
          _DiagResult(
            title: 'Protected stream API',
            detail:
                'Protected playback URLs loaded • HTTP ${response.statusCode}',
            status: _DiagStatus.ok,
          ),
        );

        await Future.wait(playbackSources(samples, preferResponseRoute: true).map(_probeStream));
        return;
      } catch (e) {
        lastError = e;
      } finally {
        _activeClients.remove(api);
        api.close();
      }
    }

    _add(
      _DiagResult(
        title: 'Protected stream API',
        detail:
            'Could not load protected playback URLs: '
            '${_shortError(lastError ?? 'unavailable')}',
        status: mirrorBackup.isNotEmpty
            ? _DiagStatus.warning
            : _DiagStatus.fail,
      ),
    );

    if (mirrorBackup.isNotEmpty) {
      _add(
        _DiagResult(
          title: 'GitHub stream backup',
          detail:
              '${mirrorBackup.length} direct backup line(s) available '
              'without the protected API.',
          status: _DiagStatus.ok,
        ),
      );
      await Future.wait(mirrorBackup.take(2).map(_probeStream));
    }
  }

  Future<void> _probeStream(Map<String, dynamic> sample) async {
    final urlText = (sample['stream_url'] ?? '').toString().trim();
    final uri = Uri.tryParse(urlText);
    if (uri == null || !uri.hasScheme) return;

    final type = _streamType(sample);
    final label = sanitiseDiagnosticText(
      (sample['label'] ?? 'Line').toString(),
    );
    const host = 'Stream host'; // V3-46: never show upstream hosts
    if (_cancelled) return;
    final started = DateTime.now();
    final client = http.Client();
    _activeClients.add(client);

    try {
      final request = http.Request('GET', uri)
        ..headers['Accept'] = '*/*'
        ..headers['Range'] = 'bytes=0-1024';

      if (!kIsWeb) {
        final referer = (sample['referer'] ?? '').toString().trim();
        final origin = (sample['origin'] ?? '').toString().trim();
        if (referer.isNotEmpty) request.headers['Referer'] = referer;
        if (origin.isNotEmpty) request.headers['Origin'] = origin;
      }

      final response = await client
          .send(request)
          .timeout(const Duration(seconds: 6));

      final code = response.statusCode;
      final ok = code == 200 || code == 206 || (code >= 300 && code < 400);

      // Read only the first response chunk. This is reachability testing,
      // not video relaying or downloading.
      try {
        await response.stream.first.timeout(const Duration(seconds: 2));
      } catch (error, stack) {
        logCaughtError('network diagnostics', error, stack);
      }

      _add(
        _DiagResult(
          title: '$label • $type',
          detail: ok
              ? '$host reachable • HTTP $code • ${_ms(started)} ms'
              : '$host reached but returned HTTP $code',
          status: ok
              ? _DiagStatus.ok
              : (code == 401 || code == 403
                    ? _DiagStatus.warning
                    : _DiagStatus.fail),
        ),
      );
    } on TimeoutException {
      _add(
        _DiagResult(
          title: '$label • $type',
          detail: '$host timed out on this network.',
          status: _DiagStatus.fail,
        ),
      );
    } catch (e) {
      _add(
        _DiagResult(
          title: '$label • $type',
          detail: kIsWeb
              ? '$host browser test failed. CORS or network access may be blocking it.'
              : '$host direct test failed: ${_shortError(e)}',
          status: kIsWeb ? _DiagStatus.warning : _DiagStatus.fail,
        ),
      );
    } finally {
      _activeClients.remove(client);
      client.close();
    }
  }

  String _streamType(Map<String, dynamic> row) {
    final declared = (row['stream_type'] ?? 'auto').toString().toLowerCase();
    final url = (row['stream_url'] ?? '').toString().toLowerCase();

    if (declared == 'hls' || declared == 'm3u8' || url.contains('.m3u8')) {
      return 'HLS';
    }
    if (declared == 'dash' || declared == 'mpd' || url.contains('.mpd')) {
      return 'DASH';
    }
    if (declared == 'flv' || url.contains('.flv')) return 'FLV';
    if (declared == 'mp4' || url.contains('.mp4')) return 'MP4';
    return 'Auto';
  }

  int _ms(DateTime started) =>
      DateTime.now().difference(started).inMilliseconds;

  String _shortError(Object e) => sanitiseDiagnosticText(e.toString());

  Future<void> _copyReport() async {
    final info = await PackageInfo.fromPlatform();
    final unknownNames = await UnknownFootballNames.loadPersisted();
    final lines = [
      'NCA Viewer ${info.version} (${info.buildNumber})',
      if (_running) 'Partial report',
      if (VpnRoute.active != null) VpnRoute.active! ? 'VPN on' : 'VPN off',
      'Checked at ${DateTime.now().toUtc().toIso8601String()}',
      for (final row in _results)
        '${row.title}: ${row.status.name}'
            "${RegExp(r'\bHTTP [0-9]{3}\b|\b[0-9]+ ms\b', caseSensitive: false).allMatches(row.detail).map((m) => ' · ${m[0]}').join()}",
      // Viewer-7: unknown team/league aliases awaiting curation (local log).
      if (unknownNames.isNotEmpty) 'Unknown football names:',
      ...unknownNames.map((name) => '  $name'),
    ];
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(viewerText(context, 'Connection report copied.', 'ချိတ်ဆက်မှု အစီရင်ခံစာ ကူးပြီးပါပြီ။'))),
      );
    }
  }

  static const _resultOrder = [
    'Supabase',
    'Public API / Cloudflare',
    'Public API / Vercel',
    'Public API',
    'GitHub match mirror',
    'Soco source (direct)',
    'Protected stream API',
    'GitHub stream backup',
  ];

  List<_DiagResult> _orderedResults() {
    int rank(_DiagResult result) {
      final index = _resultOrder.indexOf(result.title);
      return index < 0 ? _resultOrder.length : index;
    }

    return [..._results]..sort((a, b) {
        final byRank = rank(a).compareTo(rank(b));
        return byRank != 0 ? byRank : a.title.compareTo(b.title);
      });
  }

  @override
  Widget build(BuildContext context) {
    final hasFailures = _results.any((result) => result.status == _DiagStatus.fail);
    final hasWarnings = _results.any((result) => result.status == _DiagStatus.warning);
    final allPassed = !_running && _results.isNotEmpty && !hasFailures && !hasWarnings;
    final summary = _running
        ? viewerText(context, 'Testing app connections…', 'ချိတ်ဆက်မှုများ စစ်နေပါတယ်…')
        : _results.isEmpty
            ? viewerText(context, 'Tap Run checks to test this connection', 'စစ်ရန် နှိပ်ပါ')
            : hasFailures
                ? viewerText(context, 'Some connection checks failed',
                    'စစ်ဆေးမှု တချို့ မအောင်မြင်ပါ')
                : hasWarnings
                    ? viewerText(context,
                        'Connection checks completed with warnings',
                        'သတိပေးချက်များဖြင့် စစ်ဆေးပြီးပါပြီ')
                    : viewerText(context, 'All connection checks passed',
                        'စစ်ဆေးမှုအားလုံး အောင်မြင်ပါသည်');

    return Scaffold(
      appBar: AppBar(
        title: Text(viewerText(context, 'Connection check', 'ချိတ်ဆက်မှု စစ်ဆေးခြင်း')),
        actions: [
          IconButton(
            tooltip: viewerText(context, 'Copy report', 'အစီရင်ခံစာ ကူးရန်'),
            icon: const Icon(Icons.copy),
            onPressed: _results.isEmpty ? null : _copyReport,
          ),
          IconButton(
            tooltip: viewerText(context, 'Run again', 'ပြန်စမ်းရန်'),
            onPressed: _running ? null : _run,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    allPassed
                        ? Icons.verified_rounded
                        : Icons.network_check_rounded,
                    size: 34,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            summary,
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(viewerText(context,
                            'This checks whether NCA can reach its services on your current connection.',
                            'လက်ရှိ အင်တာနက်ဖြင့် NCA ဝန်ဆောင်မှုများ ရမရ စစ်သည်။')),
                        if (!_running && (hasFailures || hasWarnings))
                          Text(viewerText(context,
                              'Next step: try another connection (or VPN on/off), then run the checks again. Technical details are under each result.',
                              'နောက်တစ်ဆင့်: အခြား ချိတ်ဆက်မှု စမ်းပြီး ပြန်စစ်ပါ။')),
                        ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          title: Text(viewerText(
                              context, 'Details', 'အသေးစိတ်')),
                          children: [
                            Align(
                              alignment: Alignment.centerLeft,
                              child: Text(kIsWeb
                                  ? 'Turn VPN off before a VPN-free test. Browser CORS can affect results.'
                                  : 'Turn VPN off before a VPN-free test. Tests use the current phone connection.'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (!_running)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: FilledButton.icon(
                onPressed: _run,
                icon: const Icon(Icons.network_check_rounded),
                label: Text(viewerText(
                    context, 'Run checks', 'ချိတ်ဆက်မှု စစ်မယ်')),
              ),
            ),
          if (viewerConnectivityCached().metered)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(viewerText(context,
                  'Metered connection: checks use a small amount of mobile data.',
                  'Mobile data သုံးနေသည်: စစ်ဆေးမှုတွင် data အနည်းငယ် ကုန်မည်။')),
            ),
          if (_running) ...[
            const SizedBox(height: 10),
            const LinearProgressIndicator(),
          ],
          const SizedBox(height: 10),
          // V39: stable placeholder order regardless of completion order;
          // rows appear in their final slot instead of jumping around.
          ..._orderedResults().map((result) => _ResultTile(result: result)),
          const SizedBox(height: 14),
          if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) ...[
            Card(
              child: ListTile(
                leading: const Icon(Icons.system_update_alt_rounded),
                title: const Text(
                  'App updates',
                  style: TextStyle(fontWeight: FontWeight.w900),
                ),
                subtitle: const Text(
                  'NCA can check, download and open the latest APK installer directly.',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => AppUpdateService.check(context, force: true),
              ),
            ),
            const SizedBox(height: 14),
          ],
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(viewerText(context, 'How lines are chosen', 'လိုင်း ရွေးချယ်ပုံ'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
            children: const [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Healthy HLS (.m3u8) lines are preferred first. If a line fails, '
                  'the player can try the next configured line. A network or host '
                  'block still requires a directly reachable authorized source.',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

enum _DiagStatus { ok, warning, fail }

class _DiagResult {
  const _DiagResult({
    required this.title,
    required this.detail,
    required this.status,
  });

  final String title;
  final String detail;
  final _DiagStatus status;
}

class _ResultTile extends StatelessWidget {
  const _ResultTile({required this.result});

  final _DiagResult result;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    final (icon, color) = switch (result.status) {
      _DiagStatus.ok => (Icons.check_circle_rounded, Colors.green),
      _DiagStatus.warning => (Icons.warning_amber_rounded, Colors.orange),
      _DiagStatus.fail => (Icons.cancel_rounded, colors.error),
    };

    final statusWord = switch (result.status) {
      _DiagStatus.ok => viewerText(context, 'OK', 'ကောင်းသည်'),
      _DiagStatus.warning => viewerText(context, 'Warning', 'သတိပေးချက်'),
      _DiagStatus.fail => viewerText(context, 'Failed', 'မအောင်မြင်'),
    };
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        label: '${result.title}: $statusWord. ${result.detail}',
        child: ListTile(
          leading: Icon(icon, color: color),
          title: Text(
            result.title,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          subtitle: Text(result.detail),
          trailing: Text(statusWord,
              style: TextStyle(color: color, fontWeight: FontWeight.w800)),
        ),
      ),
    );
  }
}
