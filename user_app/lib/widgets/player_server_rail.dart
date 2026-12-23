import 'package:flutter/material.dart';

import '../playback_routes.dart';
import '../viewer_language.dart';

String playerServerLabel(Map<String, dynamic> source, int index) {
  final fallback = 'Line ${index + 1}';
  final label = (source['label'] ?? source['resolution'] ?? '')
      .toString()
      .trim();
  if (label.isEmpty || label.length > 80) return fallback;
  if (RegExp(r'[/?:=&@\\]').hasMatch(label) ||
      RegExp(
        r'\b(?:referer|origin|authorization|token|key|kid)\s*[:=]',
        caseSensitive: false,
      ).hasMatch(label) ||
      RegExp(r'\b[0-9a-f]{24,}\b', caseSensitive: false).hasMatch(label)) {
    return fallback;
  }
  final repeated = RegExp(
    r'^\s*([^·•|]+?)\s*[·•|]\s*\1(?=\s*[·•|]|$)',
    caseSensitive: false,
  ).firstMatch(label);
  if (repeated == null) return label;
  return label
      .replaceRange(repeated.start, repeated.end, repeated.group(1)!)
      .trim();
}

/// Current line plus a vertical chooser for an active player.
///
/// Only the public display label is rendered. Stream URLs, request headers and
/// key material are deliberately ignored.
class PlayerServerRail extends StatelessWidget {
  const PlayerServerRail({
    super.key,
    required this.sources,
    required this.selectedIndex,
    required this.onSelected,
    this.failedIndices = const <int>{},
    this.loadingIndex,
  });

  final List<Map<String, dynamic>> sources;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final Set<int> failedIndices;
  final int? loadingIndex;

  @override
  Widget build(BuildContext context) {
    final visible = List<int>.generate(sources.length, (i) => i);
    if (visible.isEmpty) return const SizedBox.shrink();

    var selectedPrimary = selectedIndex;
    if (selectedIndex >= 0 &&
        selectedIndex < sources.length &&
        !isVisiblePlaybackLine(sources[selectedIndex])) {
      final fallbackId = (sources[selectedIndex]['id'] ?? '')
          .toString()
          .replaceFirst(RegExp(r'-vpn-free$'), '');
      for (final original in visible) {
        if ((sources[original]['id'] ?? '').toString() == fallbackId) {
          selectedPrimary = original;
          break;
        }
      }
    }
    final current = visible.contains(selectedPrimary)
        ? selectedPrimary
        : visible.first;
    final colors = Theme.of(context).colorScheme;
    String format(int index) {
      final type =
          (sources[index]['streamType'] ?? sources[index]['stream_type'] ?? '')
              .toString()
              .toLowerCase();
      return const {
            'hls': 'HLS',
            'dash': 'DASH',
            'mpd': 'DASH',
            'mp4': 'MP4',
            'flv': 'FLV',
          }[type] ??
          '';
    }

    String statusText(int index) => failedIndices.contains(index)
        ? viewerText(context, 'Failed', 'မအောင်မြင်')
        : loadingIndex == index
            ? viewerText(context, 'Loading', 'ဖွင့်နေသည်')
            : index == current
                ? viewerText(context, 'Current', 'လက်ရှိ')
                : '';
    String detail(int index) {
      final resolution =
          (sources[index]['resolution'] ?? '').toString().trim();
      return [
        if (format(index).isNotEmpty) format(index),
        if (resolution.isNotEmpty && resolution.length <= 16) resolution,
        if (statusText(index).isNotEmpty) statusText(index),
      ].join(' · ');
    }

    // One flat chip only (no ListTile title+subtitle double layer, no
    // green frame): check + label/detail on a single 34dp row.
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 2, 8, 2),
      child: Material(
        key: const ValueKey('player-server-rail'),
        color: Colors.black.withValues(alpha: .55),
        borderRadius: BorderRadius.circular(999),
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            builder: (sheetContext) => SafeArea(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(sheetContext).height * .6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ListTile(
                      minTileHeight: 44,
                      title: Text(viewerText(
                          sheetContext, 'Choose line', 'လိုင်း ရွေးပါ')),
                      trailing: IconButton(
                        tooltip:
                            viewerText(sheetContext, 'Close', 'ပိတ်မယ်'),
                        icon: const Icon(Icons.close_rounded, size: 20),
                        style: IconButton.styleFrom(
                            minimumSize: const Size(36, 36),
                            padding: EdgeInsets.zero,
                            tapTargetSize:
                                MaterialTapTargetSize.shrinkWrap),
                        constraints: const BoxConstraints(
                            minWidth: 36, minHeight: 36),
                        padding: EdgeInsets.zero,
                        onPressed: () => Navigator.pop(sheetContext),
                      ),
                    ),
                    Flexible(
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: visible.length,
                        itemBuilder: (_, position) {
                          final index = visible[position];
                          return ListTile(
                            key: ValueKey('player-line-chip-$index'),
                            minTileHeight: 44,
                            selected: index == current,
                            leading: Icon(
                              index == current
                                  ? Icons.check_rounded
                                  : failedIndices.contains(index)
                                  ? Icons.error_outline_rounded
                                  : Icons.play_arrow,
                              size: 20,
                            ),
                            title: Text(playerServerLabel(sources[index], index),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis),
                            subtitle: detail(index).isEmpty
                                ? null
                                : Text(detail(index)),
                            onTap: () {
                              Navigator.pop(sheetContext);
                              if (index != current) onSelected(index);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          child: SizedBox(
            height: 34,
            child: Row(
              children: [
                const SizedBox(width: 10),
                Icon(
                  Icons.check_rounded,
                  key: ValueKey('player-line-check-$current'),
                  size: 16,
                  color: colors.primary,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    [
                      playerServerLabel(sources[current], current),
                      if (detail(current).isNotEmpty) detail(current),
                      viewerText(context, 'Change line', 'လိုင်း ပြောင်းမယ်'),
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600),
                  ),
                ),
                if (loadingIndex == current)
                  SizedBox(
                    key: ValueKey('player-line-loading-$current'),
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.primary,
                    ),
                  )
                else
                  const Icon(Icons.expand_more,
                      size: 18, color: Colors.white70),
                const SizedBox(width: 8),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
