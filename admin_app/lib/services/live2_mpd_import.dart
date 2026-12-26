import 'connected_channel_source.dart';
import 'error_logging.dart';
import 'source_match_suggestions.dart';

/// One-tap import of Live 2 (repository) MPD/DASH lines into Live matches.
///
/// Reuses the existing channel-source-sync actions only: `catalog`
/// (kind=event, the same confirmed catalogue Live 2 shows), `details`
/// for an entry's plainly published streams, and `add_match`, whose RPC
/// copies stream_url/stream_type/referer/origin/key_id/key_data into the
/// match and dedupes identical URL+key lines server-side. No new route,
/// no Vercel traffic and no KV writes are added.
typedef Live2MpdRequest = Future<Map<String, dynamic>> Function(
  String action,
  Map<String, dynamic> fields,
);

/// True only for a DASH/MPD line. HLS (.m3u8) and webview lines are never
/// imported by the MPD buttons. A query string or fragment after `.mpd`
/// (`.mpd?token=...`, `.mpd#...`) still counts: only the URL path is
/// checked, so a fake `.mpd` inside an .m3u8 URL's query never counts.
bool isLive2MpdLine(Map<dynamic, dynamic> line) {
  if (line['use_webview'] == true) return false;
  final type = '${line['stream_type'] ?? line['type'] ?? ''}'
      .trim()
      .toLowerCase();
  if (type.contains('dash') || type == 'mpd') return true;
  if (type.contains('hls') || type.contains('m3u8')) return false;
  final url = '${line['stream_url'] ?? line['url'] ?? ''}'.trim();
  var path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
  if (path.isEmpty) {
    // Unparseable/relative URL: strip query and fragment by hand.
    path = url.split('?').first.split('#').first.toLowerCase();
  }
  return path.endsWith('.mpd');
}

Map<String, dynamic> _entrySource(Map<String, dynamic> entry) {
  final meta = entry['event_meta'];
  final map = meta is Map ? Map<String, dynamic>.from(meta) : const {};
  return {
    'home_team': map['home_team'] ?? entry['home_team'] ?? '',
    'away_team': map['away_team'] ?? entry['away_team'] ?? '',
    'match_time': map['kickoff_at'] ?? entry['kickoff_at'] ?? '',
  };
}

/// Live 2 catalogue entries that are the same fixture as [match]: exact
/// normalised home/away teams and a confirmed kickoff within two hours
/// (destinationScore's team-only score is rejected, so an entry without a
/// trusted kickoff is never auto-imported into the wrong match).
List<Map<String, dynamic>> live2EntriesForMatch(
  Map<String, dynamic> match,
  List<Map<String, dynamic>> entries,
) {
  final scored = <(int, Map<String, dynamic>)>[];
  for (final entry in entries) {
    final score = destinationScore(_entrySource(entry), match);
    if (score >= 180) scored.add((score, entry));
  }
  scored.sort((a, b) => b.$1.compareTo(a.$1));
  return [for (final item in scored) item.$2];
}

class Live2MpdImportResult {
  const Live2MpdImportResult({
    this.checked = 0,
    this.added = 0,
    this.alreadyExisted = 0,
    this.noMpdMatches = 0,
    this.failed = 0,
  });

  /// Live matches checked.
  final int checked;

  /// MPD lines newly added.
  final int added;

  /// MPD lines already on the match (dedupe hit).
  final int alreadyExisted;

  /// Checked matches with no matching Live 2 MPD line.
  final int noMpdMatches;

  /// Lines/entries that failed (e.g. DRM configuration required).
  final int failed;

  Live2MpdImportResult operator +(Live2MpdImportResult other) =>
      Live2MpdImportResult(
        checked: checked + other.checked,
        added: added + other.added,
        alreadyExisted: alreadyExisted + other.alreadyExisted,
        noMpdMatches: noMpdMatches + other.noMpdMatches,
        failed: failed + other.failed,
      );
}

class Live2MpdImporter {
  Live2MpdImporter({Live2MpdRequest? request})
    : _request =
          request ?? ConnectedChannelSource(source: 'repository').request;

  final Live2MpdRequest _request;

  /// Fetch the Live 2 event catalogue once (100/page, bounded).
  Future<List<Map<String, dynamic>>> fetchCatalog() async {
    final entries = <Map<String, dynamic>>[];
    for (var page = 0; page < 10; page++) {
      final data = await _request('catalog', {'kind': 'event', 'page': page});
      final rows = data['entries'];
      if (rows is! List) break;
      entries.addAll(
        rows.whereType<Map>().map((row) => Map<String, dynamic>.from(row)),
      );
      final total = (data['total'] as num?)?.toInt() ?? entries.length;
      if (rows.length < 100 || entries.length >= total) break;
    }
    return entries;
  }

  Future<Live2MpdImportResult> importForMatch(
    Map<String, dynamic> match, {
    List<Map<String, dynamic>>? catalog,
  }) async {
    final entries = live2EntriesForMatch(
      match,
      catalog ?? await fetchCatalog(),
    );
    var added = 0, existed = 0, failed = 0, mpdSeen = 0;
    final seenLineKeys = <String>{};
    for (final entry in entries) {
      final entryId = '${entry['id'] ?? ''}';
      if (entryId.isEmpty) continue;
      List<Map<dynamic, dynamic>> lines;
      try {
        final data = await _request('details', {'entry_id': entryId});
        final detail = data['entry'];
        final streams = detail is Map ? detail['streams'] : null;
        lines = streams is List ? streams.whereType<Map>().toList() : const [];
      } catch (error, stack) {
        logCaughtError('live2 mpd details', error, stack);
        failed++;
        continue;
      }
      for (final line in lines.where(isLive2MpdLine)) {
        final lineId = '${line['id'] ?? ''}';
        if (lineId.isEmpty) continue;
        // Same MPD line published by two entries is imported once.
        final identity =
            '${line['stream_url'] ?? ''}|${line['key_id'] ?? ''}|${line['key_data'] ?? ''}';
        if (!seenLineKeys.add(identity)) {
          existed++;
          mpdSeen++;
          continue;
        }
        mpdSeen++;
        try {
          final result = await _request('add_match', {
            'entry_id': entryId,
            'source_line_id': lineId,
            'match_id': '${match['id']}',
          });
          if (result['already_exists'] == true) {
            existed++;
          } else {
            added++;
          }
        } catch (error, stack) {
          logCaughtError('live2 mpd add_match', error, stack);
          failed++;
        }
      }
    }
    return Live2MpdImportResult(
      checked: 1,
      added: added,
      alreadyExisted: existed,
      noMpdMatches: mpdSeen == 0 ? 1 : 0,
      failed: failed,
    );
  }

  /// Import for every match in [matches], fetching the catalogue once.
  Future<Live2MpdImportResult> importForMatches(
    List<Map<String, dynamic>> matches, {
    void Function(int done, int total)? onProgress,
  }) async {
    final catalog = await fetchCatalog();
    var total = const Live2MpdImportResult();
    var done = 0;
    // Bounded concurrency: fast without hammering the gateway.
    var next = 0;
    Future<void> worker() async {
      while (next < matches.length) {
        final match = matches[next++];
        final result = await importForMatch(match, catalog: catalog);
        total = total + result;
        onProgress?.call(++done, matches.length);
      }
    }

    final workers = matches.length < 3 ? matches.length : 3;
    if (workers > 0) {
      await Future.wait(List.generate(workers, (_) => worker()));
    }
    return total;
  }
}
