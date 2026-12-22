import 'package:flutter/material.dart';

import '../admin_settings.dart';

/// Search text for the dashboard tool cards (Controls/Tools tabs).
/// Cards hide themselves while a query is active and does not match.
final dashboardCardQuery = ValueNotifier<String>('');

/// Tool search (checklist 72): every query word must match somewhere in
/// title+subtitle, so "live edit" finds "Edit & Delete Live" (an exact
/// phrase contains() missed it).
bool dashboardCardMatches(String title, String? subtitle, String query) {
  final haystack = '$title ${subtitle ?? ''}'.toLowerCase();
  return query
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .every(haystack.contains);
}

class DashboardActionCard extends StatelessWidget {
  const DashboardActionCard({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.iconColor,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Color iconColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ValueListenableBuilder<String>(
      valueListenable: dashboardCardQuery,
      builder: (context, query, child) {
        if (query.isNotEmpty && !dashboardCardMatches(title, subtitle, query)) {
          return const SizedBox.shrink();
        }
        return child!;
      },
      child: Card(
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: .45)),
      ),
      child: InkWell(
        onTap: onTap,
        child: ValueListenableBuilder<bool>(
          valueListenable: AdminSettings.instance.compact,
          builder: (context, compact, child) => Padding(
            padding: EdgeInsets.symmetric(
              horizontal: 12,
              vertical: compact ? 7 : 11,
            ),
            child: child,
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: .12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: iconColor, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        height: 1.3,
                      ),
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        style: TextStyle(
                          color: colors.onSurfaceVariant,
                          fontSize: 13,
                          height: 1.35,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colors.onSurfaceVariant,
                ),
            ],
          ),
          ),
      ),
    ),
    );
  }
}


/// Tool search field with clear button (checklist 72).
class DashboardCardSearch extends StatefulWidget {
  const DashboardCardSearch({super.key});
  @override
  State<DashboardCardSearch> createState() => _DashboardCardSearchState();
}

class _DashboardCardSearchState extends State<DashboardCardSearch> {
  final _controller = TextEditingController();

  // A-5: both tab fields share one query, so keep every field's text
  // in sync with it — otherwise cards stay filtered behind an empty
  // field with no clear button.
  void _syncFromQuery() {
    final query = dashboardCardQuery.value;
    if (_controller.text.trim().toLowerCase() != query) {
      _controller.value = TextEditingValue(
        text: query,
        selection: TextSelection.collapsed(offset: query.length),
      );
    }
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _controller.text = dashboardCardQuery.value;
    dashboardCardQuery.addListener(_syncFromQuery);
  }

  @override
  void dispose() {
    dashboardCardQuery.removeListener(_syncFromQuery);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
        controller: _controller,
        decoration: InputDecoration(
          isDense: true,
          prefixIcon: const Icon(Icons.search, size: 18),
          hintText: 'Search tools',
          border: const OutlineInputBorder(),
          suffixIcon: dashboardCardQuery.value.isEmpty
              ? null
              : IconButton(
                  tooltip: 'Clear search',
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () {
                    _controller.clear();
                    dashboardCardQuery.value = '';
                    setState(() {});
                  },
                ),
        ),
        onChanged: (v) {
          dashboardCardQuery.value = v.trim().toLowerCase();
          setState(() {}); // show/hide the clear button
        },
      );
}


/// Section heading that hides while a search filters out every card
/// under it (A-5), instead of leaving an orphan heading + gap.
class DashboardSectionHeading extends StatelessWidget {
  const DashboardSectionHeading({
    super.key,
    required this.title,
    required this.cardTitles,
    this.style,
  });
  final String title;
  final List<String> cardTitles;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
        valueListenable: dashboardCardQuery,
        builder: (_, query, __) {
          if (query.isNotEmpty &&
              !cardTitles.any((t) => dashboardCardMatches(t, null, query))) {
            return const SizedBox.shrink();
          }
          return Text(title, style: style);
        },
      );
}

/// "No results" line shown when a search matches no card (A-5).
class DashboardNoResults extends StatelessWidget {
  const DashboardNoResults({super.key, required this.cardTitles});
  final List<String> cardTitles;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(
        valueListenable: dashboardCardQuery,
        builder: (_, query, __) {
          if (query.isEmpty ||
              cardTitles.any((t) => dashboardCardMatches(t, null, query))) {
            return const SizedBox.shrink();
          }
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              'No tools match "$query". Clear the search to see all tools.',
              style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          );
        },
      );
}
