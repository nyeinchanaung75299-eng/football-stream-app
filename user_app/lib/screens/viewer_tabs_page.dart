import 'dart:async';
import '../viewer_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../error_logging.dart';
import '../disabled_sources_bridge.dart';
import '../viewer_navigation.dart';
import '../widgets/premium_bottom_nav.dart';
import '../widgets/tab_swipe_region.dart';
import 'home_page.dart';
import 'source_browser_page.dart';
import 'channels_page.dart';
import 'highlight_source_page.dart';
import '../app_update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  bool _userSelected = false;
  final Map<int, Widget> _pageCache = {};
  final Map<int, bool> _pageCacheActive = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    initDisabledSources();
    disabledSources.addListener(_onDisabledSources);
    _notifications.destination.addListener(_openNotification);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openNotification());
    // V31: restore the last tab across process death (not when a deep
    // link or notification destination is taking the user somewhere).
    if (widget.initialMatchId == null) unawaited(_restoreTab());

  }

  bool _isDisabled(int index) =>
      index != 0 && disabledSources.value.contains(viewerSourceTabs[index]);

  void _onDisabledSources() {
    if (mounted && _isDisabled(_index)) _select(0);
  }

  void _openNotification() {
    final destination = _notifications.destination.value;
    if (!mounted || destination == null) return;
    _userSelected = true; // V3-13: notification wins over tab restore
    _notifications.destination.value = null;
    _select(switch (destination) {
      'live2' => viewerSourceIndex('repository'),
      'channels' => 6,
      'highlights' || 'hl' => 7,
      _ => 0,
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_notifications.onResume());
      // V13: throttled (6h) update re-check on resume.
      unawaited(AppUpdateService.check(context));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    disabledSources.removeListener(_onDisabledSources);
    _notifications.destination.removeListener(_openNotification);
    super.dispose();
  }

  Future<void> _restoreTab() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getInt('viewer_last_tab_v1');
      // V3-13: let Live paint/load first; restore must not add startup
      // network for a tab the user may not even look at, and must never
      // override a notification/user selection.
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (!mounted || saved == null || _index != 0 || _userSelected) return;
      if (saved > 0 && saved < viewerSourceTabs.length) {
        _select(saved, fromRestore: true);
      }
    } catch (error) {
      debugPrint('[tabs] restore failed: $error');
    }
  }

  void _select(int index, {bool fromRestore = false}) {
    if (!fromRestore) _userSelected = true;
    if (index < 0 || index >= viewerSourceTabs.length) return;
    if (_isDisabled(index)) {
      // Swipe/restore/notification onto a kill-switched tab lands on Live.
      index = 0;
    }
    if (index == _index) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _slideDirection = index > _index ? 1 : -1;
      _visited.add(index);
      _index = index;
    });
    unawaited(
      SharedPreferences.getInstance()
          .then((prefs) => prefs.setInt('viewer_last_tab_v1', index))
          .catchError((Object e, StackTrace s) {
        logCaughtError('viewer last tab save', e, s);
        return false;
      }),
    );
  }
  Widget _page(int index) {
    // V3-13: reuse the page widget between builds; only an active-flag
    // change recreates it, so inactive tabs are not rebuilt each frame.
    final active = _index == index;
    final cached = _pageCache[index];
    if (cached != null && _pageCacheActive[index] == active) return cached;
    final page = _buildPage(index);
    _pageCache[index] = page;
    _pageCacheActive[index] = active;
    return page;
  }

  Widget _buildPage(int index) => switch (index) {
    0 => HomePage(backendReady: widget.backendReady, initialMatchId: widget.initialMatchId,
      active: _index == 0, onTabSelected: _select),
    6 => ChannelsPage(active: _index == 6, onTabSelected: _select),
    7 => HighlightsSourcePage(active: _index == 7, onTabSelected: _select),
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
    labels: viewerTabLabels(context),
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
