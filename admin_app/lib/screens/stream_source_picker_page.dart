import '../services/error_logging.dart';
import '../services/admin_identity.dart';
import 'package:flutter/material.dart';

import '../analytics_service.dart';
import '../widgets/admin_chip_row.dart';
import 'soco_import_page.dart';
import 'source_sync_health_page.dart';
import 'live_links_page.dart';
import '../services/admin_web_source_cache.dart';
import 'highlights_page.dart';
import 'stream_detector_page.dart'
    if (dart.library.html) 'stream_detector_page_web.dart';

/// Source selection lives in its own bottom navigation destination so source
/// providers do not crowd the live-management controls.
class StreamSourcePickerPage extends StatefulWidget {
  const StreamSourcePickerPage(
      {super.key, this.embedded = false, this.onSourceMutated});

  final bool embedded;

  /// Trigger guide invalidation only after a confirmed successful line save.
  final VoidCallback? onSourceMutated;

  @override
  State<StreamSourcePickerPage> createState() => _StreamSourcePickerPageState();
}

class _StreamSourcePickerPageState extends State<StreamSourcePickerPage> {
  @override
  void initState() {
    super.initState();
    try {
      AdminWebSourceCache.bindUser(
          AdminIdentity.userId);
    } catch (error) { logCaughtError('source cache bind', error); }
  }

  static const _sources = <_SourceOption>[
    _SourceOption('soco', 'Soco', Icons.sports_soccer_rounded),
    _SourceOption('yyzb', 'YYZB', Icons.sensors_rounded),
    _SourceOption('cola', 'ColaTV', Icons.tv_rounded),
    _SourceOption('fawa', 'Fawa', Icons.live_tv_rounded),
    _SourceOption('tflix', 'TFlix', Icons.stadium_rounded),
    _SourceOption('roxie', 'RoxieStreams', Icons.sports_soccer_rounded),
    _SourceOption('crichd', 'CricHD', Icons.sports_soccer_rounded),
    _SourceOption('highlights', 'Highlights', Icons.video_library_outlined),
    _SourceOption('playz', 'Manual HLS', Icons.playlist_add_rounded),
  ];

  Future<void> _open(BuildContext context, _SourceOption source) async {
    AdminWebSourceCache.rememberSource(source.id);
    AnalyticsService.capture(
      'admin source provider opened',
      properties: {'source': source.id, 'entry': 'source_picker'},
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        settings: RouteSettings(name: '/admin/stream-sources/${source.id}'),
        builder: (_) => source.id == 'highlights'
            ? const HighlightsPage()
            : SocoImportPage(
                initialSource: source.id, onMutated: widget.onSourceMutated),
      ),
    );
    if (mounted) setState(() {});
    // Source previews do not change data. Successful imports explicitly
    // invalidate dependent guides via onSourceMutated on every platform.
  }

  @override
  Widget build(BuildContext context) {
    final content = LayoutBuilder(builder: (context, constraints) {
      final columns = constraints.maxWidth >= 560 ? 3 : 2;
      return CustomScrollView(
          key: const PageStorageKey('stream-source-picker'),
          slivers: [
            SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                sliver: SliverToBoxAdapter(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text('Stream Sources',
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.w900)),
                      const SizedBox(height: 6),
                      AdminChipRow(children: [
                        ActionChip(
                            avatar: const Icon(Icons.link_rounded, size: 18),
                            label: const Text('Detect from web page'),
                            onPressed: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                    settings: const RouteSettings(
                                        name: '/admin/stream-detector'),
                                    builder: (_) =>
                                        const StreamDetectorPage()))),
                        // #25: one tap to OK/Partial/Down source badges.
                        ActionChip(
                            avatar: const Icon(
                                Icons.monitor_heart_outlined,
                                size: 18),
                            label: const Text('Source status'),
                            onPressed: () => Navigator.of(context).push<void>(
                                MaterialPageRoute(
                                    settings: const RouteSettings(
                                        name: '/admin/source-status'),
                                    builder: (_) =>
                                        const SourceSyncHealthPage()))),
                      ]),
                    ]))),
            if (AdminWebSourceCache.recentSources.isNotEmpty ||
                AdminWebSourceCache.recentMatchId != null)
              SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  sliver: SliverToBoxAdapter(
                      child: Wrap(spacing: 8, runSpacing: 8, children: [
                    if (AdminWebSourceCache.recentMatchId != null)
                      ActionChip(
                          label: const Text('Last imported match'),
                          onPressed: () => Navigator.of(context).push<void>(
                              MaterialPageRoute(
                                  builder: (_) => LiveLinksPage(
                                      initialMatchId:
                                          AdminWebSourceCache.recentMatchId)))),
                  ]))),
            SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        mainAxisExtent: 64,
                        crossAxisSpacing: 10,
                        mainAxisSpacing: 10),
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final source = _sources[index];
                      return Card(
                          margin: EdgeInsets.zero,
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                              onTap: () => _open(context, source),
                              child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                  child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(source.icon,
                                            size: 22,
                                            color: Theme.of(context)
                                                .colorScheme
                                                .primary),
                                        const SizedBox(width: 8),
                                        Flexible(child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Text(AdminWebSourceCache.recentSources.contains(source.id) ? '${source.label} · Recent' : source.label,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                textAlign: TextAlign.center,
                                                style: const TextStyle(
                                                    fontSize: 15, fontWeight: FontWeight.w800)),
                                            if (source.id == 'tflix')
                                              const Text('HLS (m3u8) only',
                                                  maxLines: 1,
                                                  style: TextStyle(fontSize: 11)),
                                          ],
                                        )),
                                      ]))));
                    }, childCount: _sources.length))),
          ]);
    });

    if (widget.embedded) return content;
    return Scaffold(
      appBar: AppBar(title: const Text('Stream Sources')),
      body: content,
    );
  }
}

class _SourceOption {
  const _SourceOption(this.id, this.label, this.icon);

  final String id;
  final String label;
  final IconData icon;
}
