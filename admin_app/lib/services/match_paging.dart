import 'package:supabase_flutter/supabase_flutter.dart';

/// Apply filters at the server and fetch every page deterministically. Server
/// row caps must not hide current matches behind older fixtures.
Future<List<Map<String, dynamic>>> loadAdminMatches(SupabaseClient db,
    {required String columns,
    bool activeOnly = false,
    bool publishedOnly = false,
    DateTime? from,
    DateTime? until,
    int maxRows = 5000,
    void Function(List<Map<String, dynamic>> firstPage)? onFirstPage}) async {
  final result = <Map<String, dynamic>>[];
  for (var offset = 0;; offset += 500) {
    if (offset >= maxRows) {
      throw StateError('Too many matches. Narrow the date range.');
    }
    var query = db.from('matches').select(columns).isFilter('deleted_at', null);
    if (activeOnly) query = query.eq('is_active', true);
    if (publishedOnly)
      query = query.eq('is_featured', true).eq('publish_state', 'published');
    // Default window keeps load-all callers off the full history (A-12);
    // live matches are always included regardless of kickoff age.
    final windowFrom = from ?? DateTime.now().toUtc().subtract(const Duration(days: 30));
    query = query.or(
        'is_live.eq.true,kickoff_at.gte.${windowFrom.toIso8601String()}');
    if (until != null) query = query.lte('kickoff_at', until.toIso8601String());
    final page = await query
        .order('kickoff_at')
        .order('id')
        .range(offset, offset + 499)
        .timeout(const Duration(seconds: 12));
    result.addAll(List<Map<String, dynamic>>.from(page));
    if (offset == 0) onFirstPage?.call(List.of(result));
    if (page.length < 500) return result;
  }
}

bool adminMatchIsFinished(Map<String, dynamic> match) =>
    match['is_finished'] == true ||
    const {'FT', 'AET', 'PEN', 'FINISHED', 'ENDED', 'FULL TIME', 'COMPLETED',
      'AWD', 'WO', 'CANC', 'ABD'}
        .contains(match['status_short']?.toString().trim().toUpperCase());
