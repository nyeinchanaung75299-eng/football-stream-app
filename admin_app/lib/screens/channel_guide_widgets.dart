part of 'my_channels_guide_page.dart';

class _ChannelImage extends StatelessWidget {
  const _ChannelImage({required this.channel});

  final TvScheduleChannel channel;

  @override
  Widget build(BuildContext context) {
    final image = channel.imageUrl;
    final fallback = Container(
      width: 38,
      height: 38,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(
        Icons.tv_rounded,
        color: Theme.of(context).colorScheme.onPrimaryContainer,
        size: 21,
      ),
    );
    if (!image.startsWith('http')) return fallback;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: ResilientLogo(
        value: image,
        channelId: channel.id,
        width: 38,
        height: 38,
        fit: BoxFit.contain,
        fallback: fallback,
      ),
    );
  }
}

class _ProgrammeRow extends StatelessWidget {
  const _ProgrammeRow({required this.listing});
  final TvScheduleListing listing;

  @override
  Widget build(BuildContext context) {
    final programme = listing.programme;
    final title = _programmeTitle(programme);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: FootballGuideColors.surface,
        border: Border.all(color: FootballGuideColors.border),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_timeLabel(programme.start),
              style: const TextStyle(
                  color: FootballGuideColors.mint,
                  fontSize: 12,
                  fontWeight: FontWeight.w900)),
          const SizedBox(height: 5),
          Text(title,
              style: const TextStyle(
                  color: FootballGuideColors.text,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                  height: 1.35)),
          if (programme.description.trim().isNotEmpty &&
              programme.description.trim() != title) ...[
            const SizedBox(height: 4),
            Text(programme.description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    color: FootballGuideColors.muted, fontSize: 12)),
          ],
        ],
      ),
    );
  }
}

class _NoChannelMatches extends StatelessWidget {
  const _NoChannelMatches({this.onClearSearch});

  final VoidCallback? onClearSearch;

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                onClearSearch == null
                    ? 'No live or upcoming TV matches are listed right now.'
                    : 'No channels match your search.',
                style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
              if (onClearSearch != null) ...[
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: onClearSearch,
                  child: const Text('Clear search'),
                ),
              ],
            ],
          ),
        ),
      );
}

class _GuideRetry extends StatelessWidget {
  const _GuideRetry({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => AdminErrorPanel(
        message: 'Could not load the TV guide. Check your connection and retry.',
        onRetry: onRetry,
        retryLabel: 'Retry loading TV guide',
      );
}
