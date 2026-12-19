import 'dart:async';
import '../viewer_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../viewer_navigation.dart';
import '../widgets/premium_bottom_nav.dart';
import '../widgets/tab_swipe_region.dart';
import 'home_page.dart';
import 'source_browser_page.dart';
import 'channels_page.dart';
import 'highlight_source_page.dart';

/// Mount pages lazily and retain their filter, scroll and loading state.
/// The native player and other pushed routes are outside this swipe region.
class ViewerTabsPage extends StatefulWidget {
  const ViewerTabsPage({super.key, this.backendReady, this.initialMatchId});
  final Future<void>? backendReady;
  final String? initialMatchId;
  @override
  State<ViewerTabsPage> createState() => _ViewerTabsPageState();
}
class _ViewerTabsPageState extends State<ViewerTabsPage> with WidgetsBindingObserver {
  int _index = 0;
  int _slideDirection = 1;
  final Set<int> _visited = {0};
  final _notifications = ViewerNotifications.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _notifications.destination.addListener(_openNotification);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openNotification());

  }

  void _openNotification() {
    final destination = _notifications.destination.value;
    if (!mounted || destination == null) return;
    _notifications.destination.value = null;
    _select(destination == 'live2' ? viewerSourceIndex('repository') : 0);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_notifications.onResume());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notifications.destination.removeListener(_openNotification);
    super.dispose();
  }

  void _select(int index) {
    if (index == _index || index < 0 || index >= viewerSourceTabs.length) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _slideDirection = index > _index ? 1 : -1;
      _visited.add(index);
      _index = index;
    });
  }
  Widget _page(int index) => switch (index) {
    0 => HomePage(backendReady: widget.backendReady, initialMatchId: widget.initialMatchId,
      active: _index == 0, onTabSelected: _select),
    6 => ChannelsPage(active: _index == 6, onTabSelected: _select),
    7 => HighlightsSourcePage(onTabSelected: _select),
    _ => SourceBrowserPage(source: viewerSourceAt(index), active: _index == index,
      onTabSelected: _select),
  };
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: kIsWeb || defaultTargetPlatform != TargetPlatform.android || _index == 0,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop && _index != 0) _select(0);
    },
    child: TabSwipeRegion(
    index: _index, count: viewerSourceTabs.length, onSelected: _select,
    child: LayoutBuilder(builder: (context, constraints) {
      final pages = Stack(fit: StackFit.expand, children: [
        for (final index in (_visited.toList()..sort()))
          Offstage(key: ValueKey('viewer-tab-$index'), offstage: _index != index,
            child: TickerMode(enabled: _index == index,
              child: FocusScope(canRequestFocus: _index == index,
                descendantsAreFocusable: _index == index,
                // Viewer-14: slide/fade the incoming tab (respecting
                // disable-animations) so a swipe has visible feedback.
                child: index != _index
                    ? _page(index)
                    : TweenAnimationBuilder<double>(
                        key: ValueKey('viewer-tab-slide-$_index'),
                        tween: Tween(begin: 0, end: 1),
                        duration: MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 220),
                        curve: Curves.easeOut,
                        builder: (context, t, child) => Transform.translate(
                          offset: Offset(_slideDirection * 28 * (1 - t), 0),
                          child: Opacity(opacity: 0.55 + 0.45 * t, child: child),
                        ),
                        child: _page(index),
                      )))),
      ]);
      // Viewer-18: NavigationRail on wide layouts; pages hide their
      // bottom nav only inside this scope.
      if (constraints.maxWidth < 900) return pages;
      return ViewerRailScope(
        child: Row(children: [
          PremiumNavigationRail(
              selectedIndex: _index, onSelected: _select),
          const VerticalDivider(width: 1),
          Expanded(child: pages),
        ]),
      );
    }),
    ),
  );
}
