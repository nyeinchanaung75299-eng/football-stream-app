import 'viewer_notifications_page.dart';
import '../services/error_logging.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../analytics_service.dart';
import '../widgets/unsaved_changes_guard.dart';
import '../widgets/admin_feedback.dart';
import '../services/myanmar_time.dart';

import 'package:uuid/uuid.dart';

import '../services/repository_logo.dart';
import '../services/admin_improvements.dart';

class LiveUploadPage extends StatefulWidget {
  const LiveUploadPage({super.key});

  @override
  State<LiveUploadPage> createState() => _LiveUploadPageState();
}

class _LiveUploadPageState extends State<LiveUploadPage> {
  final _form = GlobalKey<FormState>();
  final league = TextEditingController();
  final homeTeam = TextEditingController();
  final awayTeam = TextEditingController();
  final homeLogo = TextEditingController();
  final awayLogo = TextEditingController();
  final order = TextEditingController(text: '0');

  late DateTime kickoff = myanmarTime(
    DateTime.now().add(const Duration(hours: 1)),
  );
  late final initialKickoff = kickoff;
  final _formExit = FormExitHandle();
  // A2-4: regenerated after success, and after an uncertain attempt
  // whose form content has since changed, so a retry can never
  // overwrite the previously created match.
  String _matchId = const Uuid().v4();
  String? _uncertainPayload;
  bool isLive = false;
  bool saveAsDraft = false; // #93 draft / #82 prepare ahead, publish later
  bool notifyViewers = false;
  bool isFeatured = true;
  bool loading = false;

  @override
  void dispose() {
    for (final controller in [
      league,
      homeTeam,
      awayTeam,
      homeLogo,
      awayLogo,
      order,
    ]) {
      controller.dispose();
    }
    _formExit.dispose();
    super.dispose();
  }

  Future<void> pickDate() async {
    final result = await showDatePicker(
      context: context,
      firstDate: myanmarTime(DateTime.now()).subtract(const Duration(days: 30)),
      lastDate: myanmarTime(DateTime.now()).add(const Duration(days: 3650)),
      initialDate: kickoff,
    );
    if (result != null) {
      setState(() {
        kickoff = DateTime(
          result.year,
          result.month,
          result.day,
          kickoff.hour,
          kickoff.minute,
        );
      });
    }
  }

  Future<void> pickTime() async {
    final result = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(kickoff),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: false),
        child: child!,
      ),
    );
    if (result != null) {
      setState(() {
        kickoff = DateTime(
          kickoff.year,
          kickoff.month,
          kickoff.day,
          result.hour,
          result.minute,
        );
      });
    }
  }

  Future<void> _preview() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Viewer preview'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
        Text(league.text.trim().isEmpty ? 'Football' : league.text.trim()),
        const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _previewTeam(homeTeam.text, homeLogo.text, 'Home'),
              ),
          const Padding(padding: EdgeInsets.all(8), child: Text('vs')),
              Expanded(
                child: _previewTeam(awayTeam.text, awayLogo.text, 'Away'),
              ),
            ],
          ),
        const SizedBox(height: 12),
        Text(DateFormat('dd MMM • h:mm a', 'en_US').format(kickoff) + ' MMT'),
        Text(saveAsDraft
            ? 'Draft (not visible to viewers)'
            : isLive
                ? 'LIVE'
                : 'Scheduled'),
        const Text('0 lines · Add playback links after publishing.'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );

  Widget _previewTeam(String name, String logo, String fallback) {
    final uri = Uri.tryParse(logo.trim());
    return Column(
      children: [
        if (uri != null &&
            uri.scheme == 'https' &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty)
          Image.network(
            uri.toString(),
            height: 40,
            width: 40,
            cacheWidth: 80,
            errorBuilder: (_, __, ___) => const Icon(Icons.sports_soccer),
          ),
        Text(
          name.trim().isEmpty ? fallback : name.trim(),
          textAlign: TextAlign.center,
        ),
      ],
    );
  }

  String? _requiredName(String? value) =>
      (value ?? '').trim().isEmpty ? 'Enter a name.' : null;

  String? _validateLogo(String? value) {
    final text = (value ?? '').trim();
    if (text.isEmpty) return null;
    final uri = Uri.tryParse(text);
    return uri != null &&
            uri.scheme == 'https' &&
            uri.host.isNotEmpty &&
            uri.userInfo.isEmpty &&
            !text.contains(RegExp(r'\s'))
        ? null
        : 'Enter an HTTPS logo URL.';
  }

  Future<bool> _confirmPublish(
    String home,
    String away,
    DateTime startsAt,
  ) async {
    // #23: fuzzy duplicate check (name variants, swapped sides, ±3h).
    final List<dynamic> rows;
    try {
      rows = await Supabase.instance.client
        .from('matches')
        .select('home_team,away_team,kickoff_at')
        .gte(
          'kickoff_at',
          startsAt.subtract(const Duration(hours: 3)).toIso8601String(),
        )
        .lte(
          'kickoff_at',
          startsAt.add(const Duration(hours: 3)).toIso8601String(),
        )
        .isFilter('deleted_at', null)
          .neq('id', _matchId)
          .timeout(const Duration(seconds: 8));
    } catch (error, stack) {
      // A-11: a failed duplicate check must not block saving outright.
      logCaughtError('live upload duplicate check', error, stack);
      if (!mounted) return false;
      return await showDialog<bool>(
            context: context,
            builder: (dialog) => AlertDialog(
              title: const Text('Duplicate check unavailable'),
              content: const Text(
                'Could not check for a similar match (network problem). '
                'Save anyway?',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: const Text('Keep editing'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: const Text('Save anyway'),
                ),
              ],
            ),
          ) ==
          true;
    }
    final duplicate = isDuplicateMatch(
      home: home,
      away: away,
      kickoff: startsAt,
      existing: List<Map<String, dynamic>>.from(rows),
    );
    final futureLive =
        !saveAsDraft && isLive && startsAt.isAfter(DateTime.now());
    if (!mounted) return false;
    if (!duplicate && !futureLive) return true;
    return await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('$home vs $away'),
            content: Text(
              [
                if (duplicate) 'A similar match (same teams, kickoff within 3 hours) already exists.',
          if (futureLive) 'This match is marked LIVE, but its kickoff is in the future.',
              ].join('\n\n'),
            ),
        actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Keep editing'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Publish anyway'),
              ),
        ],
      ),
        ) ==
        true;
  }

  Future<void> save() async {
    if (loading || _form.currentState?.validate() != true) return;
    final home = homeTeam.text.trim();
    final away = awayTeam.text.trim();
    final startsAt = myanmarWallToUtc(kickoff);
    final payloadIdentity = [
      home, away, league.text.trim(), startsAt.toIso8601String(),
      saveAsDraft, isLive, isFeatured, order.text.trim(),
      homeLogo.text.trim(), awayLogo.text.trim(),
    ].join('|');
    if (_uncertainPayload != null && _uncertainPayload != payloadIdentity) {
      _matchId = const Uuid().v4();
      _uncertainPayload = null;
    }
    setState(() => loading = true);
    try {
      if (!await _confirmPublish(home, away, startsAt) || !mounted) return;
      await Supabase.instance.client
          .from('matches')
          .upsert({
            'id': _matchId,
            'league': league.text.trim(),
            'home_team': home,
            'away_team': away,
            'home_logo_url': homeLogo.text.trim().isEmpty
                ? null
                : originalRepositoryLogoUrl(homeLogo.text.trim()),
            'away_logo_url': awayLogo.text.trim().isEmpty
                ? null
                : originalRepositoryLogoUrl(awayLogo.text.trim()),
            'kickoff_at': startsAt.toIso8601String(),
            'sort_order': int.parse(order.text.trim()),
            'is_live': saveAsDraft ? false : isLive,
            'is_active': true,
            'is_featured': saveAsDraft ? false : isFeatured,
            'publish_state': saveAsDraft ? 'draft' : 'published',
            'source': 'manual',
            'status_short': (!saveAsDraft && isLive) ? 'LIVE' : 'NS',
          })
          .select('id')
          .single()
          .timeout(const Duration(seconds: 12));

      unawaited(
        AnalyticsService.capture(
        'manual match created',
        properties: {
          'is_live': isLive,
          'has_home_logo': homeLogo.text.trim().isNotEmpty,
          'has_away_logo': awayLogo.text.trim().isNotEmpty,
        },
        ),
      );
      _matchId = const Uuid().v4(); // A2-4: next save is a new match
      _uncertainPayload = null;
      if (!mounted) return;
      (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
        SnackBar(
          content: Text(saveAsDraft
              ? 'Draft match saved. Publish it from Edit & Delete Live.'
              : 'Live match uploaded.'),
        ),
      );
      if (!saveAsDraft && isLive && notifyViewers) {
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => ViewerNotificationsPage(
            initialTitle: 'Live now',
            initialBody: '$home vs $away',
          ),
          ),
        );
      }
      if (mounted) _formExit.savedPop(context);
    } on TimeoutException {
      _uncertainPayload = payloadIdentity;
      if (!mounted) return;
      (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not confirm the save. Check Matches before trying again.',
          ),
        ),
      );
    } catch (error, stack) {
      logCaughtError('live upload page', error, stack);
      unawaited(
        AnalyticsService.capture(
        'manual match create failed',
        properties: {'is_live': isLive},
        ),
      );
      if (!mounted) return;
      (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
        const SnackBar(
        content: Text('Could not publish the match. Refresh and try again.'),
        ),
      );
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return UnsavedChangesGuard(
        handle: _formExit,
        controllers: [league, homeTeam, awayTeam, homeLogo, awayLogo, order],
        busy: loading,
      dirty: () =>
          isLive || saveAsDraft || notifyViewers || !isFeatured || kickoff != initialKickoff,
        child: Scaffold(
          appBar: AppBar(title: const Text('Upload Live Match')),
          bottomNavigationBar: SafeArea(
            minimum: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            child: FilledButton.icon(
              onPressed: loading ? null : save,
              icon: loading
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                  : const Icon(Icons.cloud_upload_rounded),
              label: Text(loading
                  ? 'Uploading…'
                  : saveAsDraft
                      ? 'Save draft match'
                      : 'Upload live match'),
            ),
          ),
        body: AdminMaxWidth(
          child: Form(
            key: _form,
            child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
            children: [
              _Section(
                icon: Icons.emoji_events_outlined,
                title: 'Match details',
                child: Column(
                  children: [
                    TextFormField(
                      controller: league,
                      enabled: !loading,
                      validator: _requiredName,
                      decoration: const InputDecoration(
                        labelText: 'League *',
                        hintText: 'Premier League',
                        prefixIcon: Icon(Icons.emoji_events_outlined),
                      ),
                    ),
                    const SizedBox(height: 14),
                      LayoutBuilder(
                        builder: (context, constraints) {
                      final home = TextFormField(
                            controller: homeTeam,
                            enabled: !loading,
                            validator: _requiredName,
                            decoration: const InputDecoration(
                              labelText: 'Home team *',
                              prefixIcon: Icon(Icons.home_filled),
                            ),
                      );
                      final away = TextFormField(
                            controller: awayTeam,
                            enabled: !loading,
                            validator: (value) =>
                                _requiredName(value) ??
                                (value!.trim().toLowerCase() ==
                                        homeTeam.text.trim().toLowerCase()
                                    ? 'Choose a different team.'
                                    : null),
                            decoration: const InputDecoration(
                              labelText: 'Away team *',
                              prefixIcon: Icon(Icons.flight_takeoff_rounded),
                            ),
                      );
                      return constraints.maxWidth < 380
                              ? Column(
                                  children: [
                                    home,
                                    const SizedBox(height: 14),
                                    away,
                                  ],
                                )
                              : Row(
                                  children: [
                                    Expanded(child: home),
                                    const SizedBox(width: 10),
                                    Expanded(child: away),
                                  ],
                                );
                        },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _Section(
                icon: Icons.image_outlined,
                title: 'Team logos',
                subtitle: 'Paste direct .png/.jpg links — no gallery upload.',
                child: AdminTwoColumn(
                    first: Column(
                      children: [
                  TextFormField(
                    controller: homeLogo,
                    enabled: !loading,
                    validator: _validateLogo,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'Home logo URL',
                      hintText: 'https://.../home.png',
                      prefixIcon: Icon(Icons.link_rounded),
                    ),
                  ),
                  const SizedBox(height: 8),
                  AdminLogoPreview(
                          controller: homeLogo,
                          label: 'Home logo preview',
                        ),
                      ],
                    ),
                    second: Column(
                      children: [
                  TextFormField(
                    controller: awayLogo,
                    enabled: !loading,
                    validator: _validateLogo,
                    keyboardType: TextInputType.url,
                    autocorrect: false,
                    enableSuggestions: false,
                    decoration: const InputDecoration(
                      labelText: 'Away logo URL',
                      hintText: 'https://.../away.png',
                      prefixIcon: Icon(Icons.link_rounded),
                    ),
                  ),
                  const SizedBox(height: 8),
                  AdminLogoPreview(
                          controller: awayLogo,
                          label: 'Away logo preview',
                        ),
                      ],
                    ),
                ),
              ),
              const SizedBox(height: 12),
              _Section(
                icon: Icons.schedule_rounded,
                title: 'Schedule • MMT',
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: loading ? null : pickDate,
                            icon: const Icon(Icons.calendar_month_rounded),
                            label: Text(
                              DateFormat('dd MMM yyyy').format(kickoff),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: loading ? null : pickTime,
                            icon: const Icon(Icons.schedule_rounded),
                            label: Text(
                                DateFormat('h:mm a', 'en_US').format(kickoff),
                              ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: order,
                      enabled: !loading,
                      validator: (value) {
                        final position = int.tryParse((value ?? '').trim());
                          return position == null ||
                                  position < -2147483648 ||
                                  position > 2147483647
                              ? 'Enter a valid whole number.'
                              : null;
                      },
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Display order *',
                        prefixIcon: Icon(Icons.format_list_numbered_rounded),
                      ),
                    ),
                    const SizedBox(height: 8),
                      // #85: both zones, so kickoff is never entered wrong.
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          kickoffZoneLabel(myanmarWallToUtc(kickoff)),
                          style: TextStyle(color: colors.onSurfaceVariant),
                        ),
                      ),
                    SwitchListTile.adaptive(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                        title: const Text(
                          'Save as draft (publish later)',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                        subtitle: const Text(
                          'Prepare ahead; viewers do not see it until you publish from Edit & Delete Live.',
                        ),
                        value: saveAsDraft,
                        onChanged: loading
                            ? null
                            : (v) => setState(() {
                                  saveAsDraft = v;
                                  if (v) notifyViewers = false;
                                }),
                      ),
                      SwitchListTile.adaptive(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 4,
                        ),
                      title: const Text(
                        'Mark as LIVE now',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      subtitle: Text(
                        isLive
                            ? 'The LIVE badge will be shown immediately.'
                            : 'You can turn this on later.',
                        style: TextStyle(color: colors.onSurfaceVariant),
                      ),
                      value: isLive,
                        onChanged: loading || saveAsDraft
                            ? null
                            : (v) => setState(() => isLive = v),
                    ),
                  ],
                ),
              ),
              SwitchListTile.adaptive(
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 4),
                title: const Text('Featured match'),
                subtitle: Text(saveAsDraft
                    ? 'Drafts are not featured until published.'
                    : 'Shown in the featured list for viewers.'),
                value: isFeatured,
                onChanged: loading || saveAsDraft
                    ? null
                    : (value) => setState(() => isFeatured = value),
              ),
              if (isLive && !saveAsDraft)
                SwitchListTile(
                  title: const Text('Notify viewers after publish'),
                  value: notifyViewers,
                    onChanged: loading
                        ? null
                        : (value) => setState(() => notifyViewers = value),
                ),
              OutlinedButton.icon(
                onPressed: loading ? null : _preview,
                icon: const Icon(Icons.visibility_outlined),
                label: const Text('Preview as Viewer'),
              ),
            ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section({
    required this.icon,
    required this.title,
    required this.child,
    this.subtitle,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;

    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: colors.outlineVariant.withValues(alpha: .5)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: .1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: colors.primary, size: 21),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
              ],
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 7),
              Text(
                subtitle!,
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
              ),
            ],
            const SizedBox(height: 16),
            child,
          ],
        ),
      ),
    );
  }
}
