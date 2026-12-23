import 'package:flutter/material.dart';

/// Filter/setting chips in exactly one row (user layout taste):
/// scrolls sideways instead of wrapping onto a second row when the
/// labels or the font-size setting get wide. A-29: the selected chip
/// is scrolled into view on first build / when it changes, and a
/// fade at the right edge hints that more chips exist.
class AdminChipRow extends StatefulWidget {
  const AdminChipRow({
    super.key,
    required this.children,
    this.spacing = 6,
    this.selectedIndex,
  });

  final List<Widget> children;
  final double spacing;
  final int? selectedIndex;

  @override
  State<AdminChipRow> createState() => _AdminChipRowState();
}

class _AdminChipRowState extends State<AdminChipRow> {
  final _controller = ScrollController();
  List<GlobalKey> _keys = const [];

  @override
  void initState() {
    super.initState();
    _syncKeys();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  @override
  void didUpdateWidget(AdminChipRow old) {
    super.didUpdateWidget(old);
    _syncKeys();
    if (old.selectedIndex != widget.selectedIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  void _syncKeys() {
    if (_keys.length != widget.children.length) {
      _keys = [for (var i = 0; i < widget.children.length; i++) GlobalKey()];
    }
  }

  void _reveal() {
    final index = widget.selectedIndex;
    if (!mounted || index == null || index < 0 || index >= _keys.length) {
      return;
    }
    final target = _keys[index].currentContext;
    if (target != null) {
      Scrollable.ensureVisible(target,
          alignment: 0.5, duration: const Duration(milliseconds: 200));
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fade = Theme.of(context).scaffoldBackgroundColor;
    return Stack(
      children: [
        SingleChildScrollView(
          controller: _controller,
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < widget.children.length; i++) ...[
                if (i > 0) SizedBox(width: widget.spacing),
                KeyedSubtree(key: _keys[i], child: widget.children[i]),
              ],
            ],
          ),
        ),
        Positioned(
          right: 0,
          top: 0,
          bottom: 0,
          width: 18,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [fade.withValues(alpha: 0), fade],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
