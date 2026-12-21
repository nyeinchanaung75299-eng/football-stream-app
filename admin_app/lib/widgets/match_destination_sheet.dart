import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../admin_settings.dart';
import '../source_match_search.dart';

class MatchDestinationSheet extends StatefulWidget {
  const MatchDestinationSheet({super.key, required this.matches});
  final List<Map<String, dynamic>> matches;
  @override
  State<MatchDestinationSheet> createState() => _MatchDestinationSheetState();
}

class _MatchDestinationSheetState extends State<MatchDestinationSheet> {
  String query = '';
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
    final matches = widget.matches
        .where((row) => sourceMatchMatchesQuery(row, query))
        .toList();
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .72,
      minChildSize: .4,
      maxChildSize: .9,
      builder: (context, controller) => Column(children: [
        const Padding(
            padding: EdgeInsets.all(12),
            child: Text('Choose NCA match',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800))),
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: TextField(
              controller: _search,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Search teams or leagues',
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: query.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close),
                          onPressed: () => setState(() {
                            _search.clear();
                            query = '';
                          }),
                        )),
              onChanged: (value) => setState(() => query = value),
            )),
        Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Semantics(
                liveRegion: true,
                child: Text(
                    '${matches.length} of ${widget.matches.length} matches',
                    style: const TextStyle(fontSize: 12)),
              ),
            )),
        Expanded(
            child: matches.isEmpty
                ? Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      const Text('No matching NCA matches.'),
                      if (query.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        OutlinedButton(
                          onPressed: () => setState(() {
                            _search.clear();
                            query = '';
                          }),
                          child: const Text('Clear search'),
                        ),
                      ],
                    ]),
                  )
                : ListView.builder(
                    controller: controller,
                    itemCount: matches.length,
                    itemBuilder: (context, index) {
                      final match = matches[index];
                      final instant = DateTime.tryParse(
                          match['kickoff_at']?.toString() ?? '');
                      final time =
                          instant == null ? null : AdminSettings.instance.displayTime(instant);
                      return ListTile(
                        leading: const Icon(Icons.sports_soccer),
                        title: Text(
                            '${match['home_team']} vs ${match['away_team']}'),
                        subtitle: Text(
                            '${match['league'] ?? ''}${time == null ? '' : ' • ${DateFormat('dd MMM, h:mm a').format(time) + AdminSettings.instance.zoneSuffix}'}'),
                        onTap: () =>
                            Navigator.pop(context, match['id'].toString()),
                      );
                    },
                  )),
      ]),
    );
  }
}
