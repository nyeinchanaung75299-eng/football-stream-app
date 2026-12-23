import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../analytics_service.dart';
import '../network_endpoints.dart';
import '../viewer_helpers.dart';
import '../viewer_language.dart';
import '../viewer_preferences.dart';
import '../line_report_service.dart';

/// Compact settings section for Viewer improvements (B1/F3/F4).
/// Local-only; every toggle writes through ViewerPreferences.
class ViewerSettingsSection extends StatelessWidget {
  const ViewerSettingsSection({super.key});

  @override
  Widget build(BuildContext context) {
    final prefs = ViewerPreferences.instance;
    return AnimatedBuilder(
      animation: prefs,
      builder: (context, _) {
        Widget toggle(
          IconData icon,
          String en,
          String my,
          bool value,
          ValueChanged<bool> onChanged,
        ) => SwitchListTile(
          contentPadding: EdgeInsets.zero,
          secondary: Icon(icon),
          title: Text(
            viewerText(context, en, my),
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          value: value,
          onChanged: onChanged,
        );
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            toggle(
              Icons.data_saver_on_outlined,
              'Data saver',
              'Data ချွေတာရန်',
              prefs.dataSaver,
              (v) => prefs.update(() => prefs.dataSaver = v),
            ),
            toggle(
              Icons.wifi_outlined,
              'HD on Wi-Fi only',
              'Wi-Fi တွင်သာ HD',
              prefs.wifiOnlyHd,
              (v) => prefs.update(() => prefs.wifiOnlyHd = v),
            ),
            toggle(
              Icons.warning_amber_outlined,
              'Warn on mobile data (HD)',
              'Mobile data HD သတိပေးရန်',
              prefs.meteredWarning,
              (v) => prefs.update(() => prefs.meteredWarning = v),
            ),
            toggle(
              Icons.play_circle_outline,
              'Auto best line',
              'အကောင်းဆုံး line အလိုအလျောက်',
              prefs.autoBestLine,
              (v) => prefs.update(() => prefs.autoBestLine = v),
            ),
            toggle(
              Icons.visibility_off_outlined,
              'Spoiler-free',
              'ရလဒ် ဖျောက်ထားရန်',
              prefs.spoilerFree,
              (v) => prefs.update(() => prefs.spoilerFree = v),
            ),
            toggle(
              Icons.phone_android_outlined,
              'Low-end mode (less animation, smaller logos)',
              'ဖုန်းအဟောင်း mode (animation/logo လျှော့)',
              prefs.lowEndMode,
              (v) => prefs.update(() => prefs.lowEndMode = v),
            ),
            toggle(
              Icons.motion_photos_off_outlined,
              'Reduced motion',
              'လှုပ်ရှားမှု လျှော့ရန်',
              prefs.reducedMotion,
              (v) => prefs.update(() => prefs.reducedMotion = v),
            ),
            toggle(
              Icons.headphones_outlined,
              'Background play (audio)',
              'နောက်ခံတွင် အသံဆက်ဖွင့်ရန်',
              prefs.backgroundPlay,
              (v) => prefs.update(() => prefs.backgroundPlay = v),
            ),
            toggle(
              Icons.route_outlined,
              'Show connection route',
              'ချိတ်ဆက်မှု လမ်းကြောင်း ပြရန်',
              prefs.showRoutePill,
              (v) => prefs.update(() => prefs.showRoutePill = v),
            ),
            toggle(
              Icons.query_stats_outlined,
              'Stats for nerds',
              'အသေးစိတ် အချက်အလက် ပြရန်',
              prefs.statsForNerds,
              (v) => prefs.update(() => prefs.statsForNerds = v),
            ),
            toggle(
              Icons.do_not_disturb_on_outlined,
              'Quiet hours (${prefs.quietStartHour.toString().padLeft(2, '0')}:00-${prefs.quietEndHour.toString().padLeft(2, '0')}:00, in-app + reminders)',
              'ည တိတ်ဆိတ်ချိန် (app အတွင်း + သတိပေးချက်)',
              prefs.quietHours,
              (v) => prefs.update(() => prefs.quietHours = v),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.text_fields_rounded),
              title: Text(
                viewerText(context, 'Font size', 'စာလုံးအရွယ်'),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Wrap(
                spacing: 8,
                children: [
                  for (final (value, label) in [
                    (0.9, 'S'),
                    (1.0, 'M'),
                    (1.15, 'L'),
                    (1.3, 'XL'),
                  ])
                    ChoiceChip(
                      label: Text(label),
                      selected: (prefs.fontScale - value).abs() < 0.01,
                      onSelected: (_) =>
                          prefs.update(() => prefs.fontScale = value),
                    ),
                ],
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.bedtime_outlined),
              title: Text(
                viewerText(context, 'Sleep timer', 'အိပ်ချိန် timer'),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Wrap(
                spacing: 8,
                children: [
                  for (final minutes in [0, 15, 30, 60, 90])
                    ChoiceChip(
                      label: Text(
                        minutes == 0
                            ? viewerText(context, 'Off', 'ပိတ်')
                            : '${minutes}m',
                      ),
                      selected: prefs.sleepTimerMinutes == minutes,
                      onSelected: (_) =>
                          prefs.update(() => prefs.sleepTimerMinutes = minutes),
                    ),
                ],
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.data_usage_outlined),
              title: Text(
                viewerText(
                  context,
                  'Data used this session (estimate)',
                  'ဒီတစ်ခါ သုံးသော data (ခန့်မှန်း)',
                ),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              subtitle: Text(formatDataMb(prefs.sessionDataMb)),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.new_releases_outlined),
              title: Text(
                viewerText(context, "What's new", 'အသစ်ပါဝင်တာ'),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => showWhatsNew(context),
              // Hidden (no clutter / no Device-code section): long-press
              // copies this device's notification test code for Admin
              // test-send. The Admin helper text explains this.
              onLongPress: () async {
                final prefs = await SharedPreferences.getInstance();
                final code = prefs.getString('nca_install_id');
                if (!context.mounted) return;
                if (code == null || code.isEmpty) {
                  // A3-14: never a silent no-op; the code is created on
                  // first launch / announcement registration.
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(viewerText(context,
                        'Test code not ready yet. Enable match alerts, reopen the app, then long-press again.',
                        'Test code မရသေးပါ။ ပွဲအသိပေးချက် ဖွင့်ပြီး app ပြန်ဖွင့်ကာ ထပ်ဖိကြည့်ပါ။')),
                  ));
                  return;
                }
                await Clipboard.setData(ClipboardData(text: code));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(viewerText(context,
                        'Notification test code copied.',
                        'Notification test code ကူးပြီး။')),
                  ));
                }
              },
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.school_outlined),
              title: Text(
                viewerText(context, 'How to use', 'သုံးနည်း'),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => showOnboarding(context),
            ),
          ],
        );
      },
    );
  }
}

Future<void> showWhatsNew(BuildContext context) async {
  // V-25 (partial remainder): show the release notes cached from the
  // update manifest; never a hardcoded list that goes stale per release.
  String notes = '';
  String version = '';
  try {
    final prefs = await SharedPreferences.getInstance();
    notes = prefs.getString(whatsNewNotesPrefsKey)?.trim() ?? '';
    version = prefs.getString(whatsNewVersionPrefsKey)?.trim() ?? '';
  } catch (error) {
    debugPrint('[settings] whats new read failed: ${error.runtimeType}');
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(viewerText(dialog, "What's new", 'အသစ်ပါဝင်တာ')),
      content: Text(
        notes.isNotEmpty
            ? (version.isEmpty ? notes : 'NCA $version\n\n$notes')
            : viewerText(
                dialog,
                'Release notes for this version are not available yet. '
                    'They appear here after the next update check.',
                'ဒီ version ရဲ့ release notes မရသေးပါ။ '
                    'နောက် update check ပြီးရင် ဒီမှာ ပေါ်လာမယ်။',
              ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(dialog),
          child: Text(viewerText(dialog, 'OK', 'ရပြီ')),
        ),
      ],
    ),
  );
}

/// F5#78 three-screen onboarding, skippable.
Future<void> showOnboarding(BuildContext context) async {
  final pages = [
    (
      Icons.wifi_outlined,
      'No VPN needed',
      'VPN မလိုပါ',
      'Matches load on normal Myanmar networks. If one route is slow, the app switches automatically.',
      'မြန်မာ network ဖြင့် တိုက်ရိုက်ကြည့်နိုင်သည်။ လမ်းကြောင်းတစ်ခု နှေးလျှင် အလိုအလျောက် ပြောင်းပေးမည်။',
    ),
    (
      Icons.swap_horiz_rounded,
      'Switch lines',
      'Line ပြောင်းရန်',
      'If a line buffers, pick another line or let auto-switch handle it.',
      'Line ထစ်လျှင် အခြား line ရွေးပါ၊ သို့မဟုတ် အလိုအလျောက် ပြောင်းပေးပါလိမ့်မည်။',
    ),
    (
      Icons.data_saver_on_outlined,
      'Save data',
      'Data ချွေတာရန်',
      'Turn on Data saver in Settings to use less mobile data.',
      'Mobile data သက်သာရန် Settings တွင် Data saver ဖွင့်ပါ။',
    ),
  ];
  var index = 0;
  await showDialog<void>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, setState) {
        final page = pages[index];
        return AlertDialog(
          icon: Icon(page.$1, size: 36),
          title: Text(viewerText(dialog, page.$2, page.$3)),
          content: Text(viewerText(dialog, page.$4, page.$5)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(viewerText(dialog, 'Skip', 'ကျော်မယ်')),
            ),
            FilledButton(
              onPressed: () {
                if (index >= pages.length - 1) {
                  Navigator.pop(dialog);
                } else {
                  setState(() => index++);
                }
              },
              child: Text(
                index >= pages.length - 1
                    ? viewerText(dialog, 'Start', 'စမယ်')
                    : viewerText(dialog, 'Next', 'နောက်တစ်ခု'),
              ),
            ),
          ],
        );
      },
    ),
  );
  await ViewerPreferences.instance.update(
    () => ViewerPreferences.instance.onboardingSeen = true,
  );
}

/// F5#75 report a broken line: category picker, analytics event +
/// local queue (ids/category only, never a stream URL or key).
Future<void> showReportBrokenLine(
  BuildContext context, {
  String? matchId,
  String? channelId,
  String? lineId,
}) async {
  final categories = [
    ('not_opening', 'Does not open', 'မပွင့်ပါ'),
    ('buffering', 'Buffering / stuttering', 'ထစ်နေသည်'),
    ('no_audio', 'No audio', 'အသံမပါ'),
    ('wrong_match', 'Wrong match', 'ပွဲမှားနေသည်'),
  ];
  final picked = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                viewerText(
                  sheet,
                  'Report this line',
                  'ဒီ line ကို တိုင်ကြားရန်',
                ),
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
          for (final c in categories)
            ListTile(
              minTileHeight: 48,
              leading: const Icon(Icons.flag_outlined),
              title: Text(viewerText(sheet, c.$2, c.$3)),
              onTap: () => Navigator.pop(sheet, c.$1),
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (picked == null || !context.mounted) return;
  await ViewerPreferences.instance.queueReport({
    'category': picked,
    if (matchId != null) 'matchId': matchId,
    if (channelId != null) 'channelId': channelId,
    if (lineId != null) 'lineId': lineId,
    'at': DateTime.now().toUtc().toIso8601String(),
  });
  // Deliver to Admin via POST /reports (Cloudflare only); failures
  // stay queued and retry on the next report.
  unawaited(flushLineReports());
  await AnalyticsService.capture(
    'broken line reported',
    properties: {
      'category': picked,
      if (matchId != null) 'match_id': matchId,
      if (channelId != null) 'channel_id': channelId,
    },
  );
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          viewerText(
            context,
            'Thanks — report saved. Try another line.',
            'ကျေးဇူးတင်ပါတယ်။ အခြား line စမ်းကြည့်ပါ။',
          ),
        ),
      ),
    );
  }
}

/// B1#16/F5#77 share (text link; QR needs a new dependency, so the
/// share sheet + copy cover the same job without APK growth).
Future<void> shareMatch(
  BuildContext context, {
  required String title,
  String? matchId,
}) async {
  final text = matchShareText(
    title: title,
    matchId: matchId,
    base: vpnFreeViewerOrigin,
  );
  try {
    await SharePlus.instance.share(ShareParams(text: text, title: title));
  } catch (error, stack) {
    debugPrint('[shareMatch] $error $stack');
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            viewerText(context, 'Link copied', 'Link ကူးပြီးပါပြီ'),
          ),
        ),
      );
    }
  }
}
