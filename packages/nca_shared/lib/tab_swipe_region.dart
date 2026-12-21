import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

/// Swipe acceptance policy. The two apps deliberately differ:
/// - [body]: Viewer. Drags starting on app-bar/search chrome, the bottom
///   navigation or the wide-layout rail are ignored; a deliberate,
///   mostly-horizontal swipe (or agreeing flick) changes tab, with
///   haptic + screen-reader announcement.
/// - [edgeOrLong]: Admin (A3-38). Only an edge-start or long deliberate
///   swipe changes tab, so chip rows/sliders/text selection inside the
///   dense Admin screens are not hijacked; a fling back toward the start
///   cancels (A-60). No haptics/announcement (previous Admin behaviour).
enum TabSwipePolicy { body, edgeOrLong }

/// Adjacent tabs only. Nested horizontal scrollables and text editing
/// retain their normal gesture handling; the keyboard disables swipes.
/// Single shared copy (was diverged per app); policy preserves each
/// app's exact previous thresholds.
class TabSwipeRegion extends StatefulWidget {
  const TabSwipeRegion({
    super.key,
    required this.index,
    required this.count,
    required this.onSelected,
    required this.child,
    this.enabled = true,
    this.labels = const [],
    this.policy = TabSwipePolicy.body,
  });
  final int index, count;

  // Localised destination names for swipe announcements (body policy).
  final List<String> labels;
  final ValueChanged<int> onSelected;
  final Widget child;
  final bool enabled;
  final TabSwipePolicy policy;

  @override
  State<TabSwipeRegion> createState() => _TabSwipeRegionState();
}

class _TabSwipeRegionState extends State<TabSwipeRegion> {
  double _distance = 0;
  double _vertical = 0;
  double _startX = 0;
  bool _ignoredStart = false;
  double _height = 0;
  double _width = 0;

  @override
  Widget build(BuildContext context) {
    final enabled =
        widget.enabled && MediaQuery.viewInsetsOf(context).bottom == 0;
    return LayoutBuilder(
      builder: (context, constraints) {
        _height = constraints.maxHeight;
        _width = constraints.maxWidth;
        return GestureDetector(
          behavior: HitTestBehavior.translucent,
          onHorizontalDragStart: enabled
              ? (details) {
                  _distance = 0;
                  _vertical = 0;
                  _startX = details.globalPosition.dx;
                  // Viewer-14: body-only swipe. Drags starting on the
                  // app bar/search chrome (top), the bottom navigation
                  // (bottom), or the wide-layout NavigationRail (left)
                  // must not change tab.
                  final start = details.localPosition;
                  _ignoredStart =
                      start.dy < 56 ||
                      (_height > 0 && start.dy > _height - 72) ||
                      (_width >= 900 && start.dx < 88);
                }
              : null,
          onHorizontalDragUpdate: enabled
              ? (event) {
                  _distance += event.delta.dx;
                  _vertical += event.delta.dy.abs();
                }
              : null,
          onHorizontalDragCancel: enabled ? () => _distance = 0 : null,
          onHorizontalDragEnd: enabled
              ? (event) {
                  final delta = _distance;
                  _distance = 0;
                  if (ModalRoute.of(context)?.isCurrent == false ||
                      MediaQuery.viewInsetsOf(context).bottom > 0) {
                    return;
                  }
                  final velocity = event.primaryVelocity ?? 0;
                  if (widget.policy == TabSwipePolicy.edgeOrLong) {
                    // A fling back toward the start cancels (A-60).
                    if (velocity != 0 &&
                        velocity.sign != delta.sign &&
                        velocity.abs() > 200) {
                      return;
                    }
                    final width = MediaQuery.sizeOf(context).width;
                    final edge = _startX < 28 || _startX > width - 28;
                    if (!edge && delta.abs() < 96) return;
                    if (delta.abs() < 64 &&
                        (delta.abs() < 24 || velocity.abs() < 650)) {
                      return;
                    }
                  } else {
                    if (_ignoredStart) return;
                    // Deliberate, mostly-horizontal swipe only; diagonal
                    // list scrolling must not change source.
                    if (_vertical > delta.abs() * 0.6) return;
                    // V31: a flick must agree in sign with the delta.
                    final flick =
                        delta.abs() >= 36 &&
                        velocity.abs() >= 650 &&
                        (velocity < 0) == (delta < 0);
                    if (delta.abs() < 72 && !flick) return;
                  }
                  final next = widget.index + (delta < 0 ? 1 : -1);
                  if (next < 0 || next >= widget.count) return;
                  if (widget.policy == TabSwipePolicy.body) {
                    // Haptics are not animation; do not tie them to
                    // disableAnimations.
                    HapticFeedback.selectionClick();
                    final label = next < widget.labels.length
                        ? widget.labels[next]
                        : 'Tab ${next + 1} of ${widget.count}';
                    SemanticsService.sendAnnouncement(
                      View.of(context),
                      label,
                      Directionality.of(context),
                    );
                  }
                  widget.onSelected(next);
                }
              : null,
          child: widget.child,
        );
      },
    );
  }
}
