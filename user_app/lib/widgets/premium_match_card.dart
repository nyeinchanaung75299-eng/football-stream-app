import 'package:flutter/material.dart';
import '../app_theme.dart';
import '../myanmar_time.dart';
import '../viewer_language.dart';
import '../viewer_helpers.dart';
import 'resilient_logo.dart';
import 'package:intl/intl.dart';

// V3-15: formatters allocated once, not per card build.
final _timeFormat = DateFormat('h:mm a', 'en_US');
final _dateFormat = DateFormat('dd MMM', 'en_US');
final _weekdayFormat = DateFormat('EEE', 'en_US');

class PremiumMatchCard extends StatelessWidget {
  const PremiumMatchCard({
    super.key,
    required this.league,
    required this.homeName,
    required this.awayName,
    required this.kickoff,
    required this.isLive,
    required this.canWatch,
    required this.actionLabel,
    required this.onWatch,
    this.homeLogo,
    this.awayLogo,
    this.metaLabel,
    this.eventTitle,
    this.timeLabel,
    this.timeZoneLabel = '',
  });

  final String league;
  final String homeName;
  final String awayName;
  final DateTime? kickoff;
  final bool isLive;
  final bool canWatch;
  final String actionLabel;
  final VoidCallback onWatch;
  final String? homeLogo;
  final String? awayLogo;
  final String? metaLabel;
  final String? eventTitle;
  final String? timeLabel;
  final String timeZoneLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final accent = isLive ? Colors.redAccent : colors.primary;
    // V42: flatten decoration when animations are disabled (low-end /
    // accessibility setting) instead of gradient + large blur per card.
    final flat = MediaQuery.disableAnimationsOf(context);

    return RepaintBoundary(
      child: Container(
        decoration: BoxDecoration(
          color: flat ? colors.surface : null,
          gradient: flat
              ? null
              : LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    colors.surface,
                    colors.surfaceContainerHighest
                        .withValues(alpha: dark ? .64 : .42),
                  ],
                ),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: accent.withValues(alpha: isLive ? .34 : .16),
          ),
          boxShadow: flat
              ? const []
              : [
                  BoxShadow(
                    color: isLive
                        ? Colors.redAccent.withValues(alpha: dark ? .08 : .05)
                        : Colors.black.withValues(alpha: dark ? .13 : .05),
                    blurRadius: 12,
                    offset: const Offset(0, 6),
                  ),
                ],
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      league.isEmpty ? 'Football' : league,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: colors.onSurfaceVariant,
                        letterSpacing: .1,
                      ),
                    ),
                  ),
                  _StatusPill(
                    isLive: isLive,
                    kickoff: kickoff,
                    timeLabel: timeLabel,
                    timeZoneLabel: timeZoneLabel,
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (eventTitle?.isNotEmpty == true)
                Text(eventTitle!, textAlign: TextAlign.center, style: theme.textTheme.titleMedium)
              else Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: _Team(
                      name: homeName,
                      logo: homeLogo,
                    ),
                  ),
                  SizedBox(
                    width: 58,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'VS',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w900,
                            color: colors.onSurface,
                          ),
                        ),
                        if (kickoff != null) ...[
                          const SizedBox(height: 3),
                          Text(
                            // Viewer-12: Today/Tomorrow in Myanmar time
                            // (kickoff is already Myanmar wall time).
                            '${_dayLabel(context, kickoff!)}\n'
                            '${_dateFormat.format(kickoff!)}',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              fontWeight: FontWeight.w600,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Expanded(
                    child: _Team(
                      name: awayName,
                      logo: awayLogo,
                    ),
                  ),
                ],
              ),
              if ((metaLabel ?? '').trim().isNotEmpty) ...[
                const SizedBox(height: 5),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: colors.primary.withValues(alpha: .08),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      metaLabel!,
                      style: TextStyle(
                        color: colors.primary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 9),
              _PremiumAction(
                enabled: canWatch,
                label: _localisedActionLabel(context, actionLabel),
                matchName: eventTitle ?? '$homeName vs $awayName',
                kickoff: kickoff,
                timeZoneLabel: timeZoneLabel,
                onTap: onWatch,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.isLive,
    required this.kickoff,
    this.timeLabel,
    this.timeZoneLabel = '',
  });

  final bool isLive;
  final DateTime? kickoff;
  final String? timeLabel;
  final String timeZoneLabel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = isLive
        ? AppTheme.liveStatusText(Theme.of(context).brightness)
        : colors.primary;
    final when = kickoff == null
        ? (timeLabel?.trim() ?? '')
        : _timeFormat.format(kickoff!) +
            (timeZoneLabel.isEmpty ? '' : ' $timeZoneLabel');
    final text = isLive ? 'LIVE' : when.isEmpty ? 'SCHEDULED' : when;

    return Container(
      constraints: const BoxConstraints(maxWidth: 165),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .11),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: .18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isLive) ...[
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(
                color: Colors.redAccent,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
          ],
          Flexible(child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w900,
              letterSpacing: .35,
            ),
          )),
        ],
      ),
    );
  }
}

class _Team extends StatelessWidget {
  const _Team({
    required this.name,
    required this.logo,
  });

  final String name;
  final String? logo;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasLogo = logo != null && logo!.trim().isNotEmpty;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 46,
          height: 46,
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            color: colors.surfaceContainerHighest.withValues(alpha: .72),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: colors.outlineVariant.withValues(alpha: .28),
            ),
          ),
          // F2#53 initials placeholder when no logo loads.
          child: hasLogo
              ? ResilientLogo(
                  value: logo!,
                  width: 34,
                  height: 34,
                  fit: BoxFit.contain,
                  fallback: Center(
                    child: Text(nameInitials(name),
                        style: TextStyle(
                            fontWeight: FontWeight.w900,
                            color: colors.onSurfaceVariant)),
                  ),
                )
              : Center(
                  child: Text(nameInitials(name),
                      style: TextStyle(
                          fontWeight: FontWeight.w900,
                          color: colors.onSurfaceVariant)),
                ),
        ),
        const SizedBox(height: 8),
        Text(
          name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 13,
            height: 1.35,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }
}

String _dayLabel(BuildContext context, DateTime kickoff) {
  final today = myanmarTime(DateTime.now());
  final day = DateTime(kickoff.year, kickoff.month, kickoff.day);
  final todayDay = DateTime(today.year, today.month, today.day);
  final diff = day.difference(todayDay).inDays;
  if (diff == 0) return viewerText(context, 'Today', 'ဒီနေ့');
  if (diff == 1) return viewerText(context, 'Tomorrow', 'မနက်ဖြန်');
  // V42: Yesterday + Myanmar weekday names (kickoff is Myanmar wall time).
  if (diff == -1) return viewerText(context, 'Yesterday', 'မနေ့က');
  if (Localizations.localeOf(context).languageCode == 'my') {
    const weekdays = [
      'တနင်္လာ',
      'အင်္ဂါ',
      'ဗုဒ္ဓဟူး',
      'ကြာသပတေး',
      'သောကြာ',
      'စနေ',
      'တနင်္ဂနွေ',
    ];
    return weekdays[kickoff.weekday - 1];
  }
  return _weekdayFormat.format(kickoff);
}

/// V42: localise the known English action labels (keeping any line-count
/// suffix) instead of always rendering English.
String _localisedActionLabel(BuildContext context, String label) {
  // V3-46: source-tab CHECK/ROOMS/SOURCES labels.
  final rooms = RegExp(r'^CHECK\s+•\s+(\d+) ROOMS$').firstMatch(label);
  if (rooms != null) {
    return viewerText(context, label, 'စစ်မယ် • အခန်း ${rooms.group(1)} ခု');
  }
  if (label == 'NO STREAM ROOMS YET') {
    return viewerText(context, label, 'လိုင်းအခန်း မရှိသေးပါ');
  }
  final sources =
      RegExp(r'^(?:WATCH\s+•\s+)?(\d+) SOURCES$').firstMatch(label);
  if (sources != null) {
    return viewerText(
        context, label, 'ကြည့်မယ် • ရင်းမြစ် ${sources.group(1)} ခု');
  }
  if (label == 'VIEW LINES') {
    return viewerText(context, label, 'လိုင်းများ ကြည့်မယ်');
  }
  final match = RegExp(r'^(.*?)(\s+•\s+\d+\s+LINES)?$').firstMatch(label);
  final base = match?.group(1)?.trim() ?? label;
  final suffix = match?.group(2) ?? '';
  final localised = switch (base) {
    'WATCH LIVE' => viewerText(context, 'WATCH LIVE', 'တိုက်ရိုက် ကြည့်မယ်'),
    'WATCH' => viewerText(context, 'WATCH', 'ကြည့်မယ်'),
    'NOT READY' => viewerText(context, 'NOT READY', 'မရသေးပါ'),
    'WATCH HIGHLIGHTS' =>
      viewerText(context, 'WATCH HIGHLIGHTS', 'အနှစ်ချုပ် ကြည့်မယ်'),
    'HIGHLIGHTS NOT READY' =>
      viewerText(context, 'HIGHLIGHTS NOT READY', 'အနှစ်ချုပ် မရသေးပါ'),
    'OPENING…' => viewerText(context, 'OPENING…', 'ဖွင့်နေသည်…'),
    _ => base,
  };
  final localSuffix = suffix.isEmpty
      ? ''
      : suffix.replaceAll(
          'LINES',
          viewerText(context, 'LINES', 'လိုင်း'),
        );
  return '$localised$localSuffix';
}

class _PremiumAction extends StatelessWidget {
  const _PremiumAction({
    required this.enabled,
    required this.label,
    required this.matchName,
    required this.onTap,
    this.kickoff,
    this.timeZoneLabel = '',
  });

  final bool enabled;
  final String label;
  final String matchName;
  final VoidCallback onTap;
  final DateTime? kickoff;
  final String timeZoneLabel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Semantics(
      button: true,
      enabled: enabled,
      label: '$label. $matchName',
      // Viewer-11: explain why disabled and when to retry.
      // F4#70 screen-reader hint in the UI language.
      hint: enabled
          ? null
          : viewerText(
              context,
              kickoff == null
                  ? 'Stream not ready yet. Check again closer to kickoff.'
                  : 'Stream not ready yet. Kickoff ${_timeFormat.format(kickoff!)}${timeZoneLabel.isEmpty ? '' : ' $timeZoneLabel'}. Check again closer to kickoff.',
              'လိုင်း မရသေးပါ။ ပွဲစခါနီး ပြန်စစ်ပါ။'),
      onTap: enabled ? onTap : null,
      excludeSemantics: true,
      child: Opacity(
      opacity: enabled ? 1 : .52,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? onTap : null,
          borderRadius: BorderRadius.circular(13),
          child: Ink(
            height: 48,
            decoration: BoxDecoration(
              gradient: enabled
                  ? LinearGradient(
                      colors: [
                        colors.primary,
                        Color.lerp(colors.primary, colors.secondary, .36)!,
                      ],
                    )
                  : null,
              color: enabled
                  ? null
                  : colors.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(16),
              boxShadow: enabled
                  ? [
                      BoxShadow(
                        color: colors.primary.withValues(alpha: .20),
                        blurRadius: 16,
                        offset: const Offset(0, 7),
                      ),
                    ]
                  : const [],
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  enabled ? Icons.play_arrow_rounded : Icons.schedule_rounded,
                  size: 20,
                  color: enabled
                      ? colors.onPrimary
                      : colors.onSurfaceVariant,
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: enabled
                          ? colors.onPrimary
                          : colors.onSurfaceVariant,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: .15,
                    ),
                  ),
                ),
                if (enabled) ...[
                  const SizedBox(width: 5),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 21,
                    color: colors.onPrimary,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      ),
    );
  }
}
