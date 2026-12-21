import 'package:flutter/material.dart';

/// Adjacent tabs only. Nested horizontal scrollables and text editing retain
/// their normal gesture handling; the keyboard disables tab swipes.
class TabSwipeRegion extends StatefulWidget {
  const TabSwipeRegion({super.key, required this.index, required this.count,
    required this.onSelected, required this.child, this.enabled = true});
  final int index, count;
  final ValueChanged<int> onSelected;
  final Widget child;
  final bool enabled;

  @override
  State<TabSwipeRegion> createState() => _TabSwipeRegionState();
}

class _TabSwipeRegionState extends State<TabSwipeRegion> {
  double _distance = 0;
  double _startX = 0;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled && MediaQuery.viewInsetsOf(context).bottom == 0;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: enabled ? (e) { _distance = 0; _startX = e.globalPosition.dx; } : null,
      onHorizontalDragUpdate: enabled ? (event) {
        _distance += event.primaryDelta ?? 0;
      } : null,
      onHorizontalDragCancel: enabled ? () => _distance = 0 : null,
      onHorizontalDragEnd: enabled ? (event) {
        final delta = _distance;
        _distance = 0;
        if (ModalRoute.of(context)?.isCurrent == false ||
            MediaQuery.viewInsetsOf(context).bottom > 0) return;
        final velocity = event.primaryVelocity ?? 0;
        // A fling back toward the start cancels the swipe (A-60).
        if (velocity != 0 && velocity.sign != delta.sign && velocity.abs() > 200) return;
        // A3-38: edge-start or long deliberate swipe only, so chip rows /
        // sliders / text selection are not hijacked.
        final width = MediaQuery.sizeOf(context).width;
        final edge = _startX < 28 || _startX > width - 28;
        if (!edge && delta.abs() < 96) return;
        if (delta.abs() < 64 && (delta.abs() < 24 || velocity.abs() < 650)) return;
        final next = widget.index + (delta < 0 ? 1 : -1);
        if (next >= 0 && next < widget.count) widget.onSelected(next);
      } : null,
      child: widget.child,
    );
  }
}
