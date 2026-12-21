import 'package:flutter/material.dart';

/// Filter/setting chips in exactly one row (user layout taste):
/// scrolls sideways instead of wrapping onto a second row when the
/// labels or the font-size setting get wide.
class AdminChipRow extends StatelessWidget {
  const AdminChipRow({super.key, required this.children, this.spacing = 6});

  final List<Widget> children;
  final double spacing;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) SizedBox(width: spacing),
              children[i],
            ],
          ],
        ),
      );
}
