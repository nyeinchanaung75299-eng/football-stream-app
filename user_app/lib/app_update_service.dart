import 'dart:async';
import 'error_logging.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'analytics_service.dart';
import 'app_update_installer.dart';
import 'network_endpoints.dart';
import 'viewer_helpers.dart';
import 'viewer_language.dart';

const _vpnFreeViewerOrigin = vpnFreeViewerOrigin;

@visibleForTesting
String vpnFreeUpdateUrl(String value) {
  final trimmed = value.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      uri.host != Uri.parse(_vpnFreeViewerOrigin).host ||
      !uri.path.startsWith('/football-stream-app/releases/')) {
    return trimmed;
  }
  return uri
      .replace(
        scheme: 'https',
        host: 'nyeinchanaung75299-eng.github.io',
        port: null,
      )
      .toString();
}

const _viewerReleaseApkPath =
    '/nyeinchanaung75299-eng/football-stream-app/feed/public/releases/'
    'NCA-arm64-v8a-latest.apk';

/// Refuse unrelated or corrupted manifests before comparing version codes.
@visibleForTesting
bool validViewerRelease(Map<String, dynamic> release) {
  final uri = Uri.tryParse(release['apk_url']?.toString() ?? '');
  final digest = (release['sha256'] ?? '').toString().trim().toLowerCase();
  final version = (release['version_name'] ?? '').toString().trim();
  final size = int.tryParse(release['size_bytes']?.toString() ?? '') ?? 0;
  final build = int.tryParse(release['build_number']?.toString() ?? '') ?? 0;
  return (release['app'] == null || release['app'] == 'nca_viewer') &&
      release['abi'] == 'arm64-v8a' &&
      uri != null &&
      uri.scheme == 'https' &&
      uri.host == 'raw.githubusercontent.com' &&
      uri.path == _viewerReleaseApkPath &&
      !uri.hasQuery &&
      !uri.hasFragment &&
      RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) &&
      RegExp(r'^\d+\.\d+\.\d+$').hasMatch(version) &&
      size > 0 &&
      // V13: cap raised from 45MB so a legitimately larger future APK does
      // not silently break the update path; still bounds a corrupt manifest.
      size <= 64 * 1024 * 1024 &&
      build > 0;
}

/// V10: mandatory applies only when a newer installable build exists.
/// A stale/rolled-back manifest with mandatory:true but no newer build
/// must never soft-lock the app.
@visibleForTesting
bool mandatoryUpdateApplies({
  required bool mandatoryFlag,
  required int latestBuild,
  required int currentBuild,
}) => mandatoryFlag && latestBuild > currentBuild;
/// V13: a manifest that is otherwise a Viewer release but for another ABI.
/// Used to tell the user instead of silently never offering an update.
@visibleForTesting
bool viewerReleaseAbiMismatch(Map<String, dynamic> release) {
  final abi = release['abi']?.toString().trim() ?? '';
  if (abi.isEmpty || abi == 'arm64-v8a') return false;
  final relaxed = Map<String, dynamic>.from(release)..['abi'] = 'arm64-v8a';
  // The canonical APK path embeds the ABI; accept any arm64-named path here.
  final uri = Uri.tryParse(relaxed['apk_url']?.toString() ?? '');
  if (uri == null) return false;
  relaxed['apk_url'] = Uri(
    scheme: 'https',
    host: 'raw.githubusercontent.com',
    path: _viewerReleaseApkPath,
  ).toString();
  return validViewerRelease(relaxed);
}

/// V13: release notes are server text shown in a dialog: strip URLs and
/// cap the length so a bad manifest cannot flood or phish from the dialog.
@visibleForTesting
String sanitiseReleaseNotes(String notes) {
  final cleaned = notes
      .replaceAll(RegExp(r'https?://\S+'), '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return cleaned.length <= 500 ? cleaned : '${cleaned.substring(0, 499)}…';
}

class AppUpdateService {
  AppUpdateService._();

  static DateTime? _lastCheckAt;
  static bool _checking = false;
  static bool _downloading = false;
  // V13: re-check at most every 6 hours per process (e.g. on resume),
  // instead of once per process forever.
  static const _recheckInterval = Duration(hours: 6);

  // Prefer the release feed written atomically with signed APKs; Pages lags.
  static const _manifestUrls = <String>[
    '$rawFeedBase/releases/latest.json',
    '$githubPagesBase/releases/latest.json',
    '$_vpnFreeViewerOrigin/football-stream-app/releases/latest.json',
  ];

  @visibleForTesting
  static List<String> get manifestUrls => _manifestUrls;

  static String? _versionSummaryCache;
  static DateTime? _versionSummaryAt;
  static Future<String>? _versionSummaryInFlight;

  static Future<String> versionSummary() {
    // V3-37: static cache + in-flight dedupe (Home/Combat share it).
    final cached = _versionSummaryCache;
    final at = _versionSummaryAt;
    if (cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 30)) {
      return Future.value(cached);
    }
    return _versionSummaryInFlight ??= _versionSummary().then((value) {
      _versionSummaryCache = value;
      _versionSummaryAt = DateTime.now();
      _versionSummaryInFlight = null;
      return value;
    });
  }

  static Future<String> _versionSummary() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final currentVersion = info.version.trim().isEmpty
          ? '9.8.0'
          : info.version.trim();
      final currentBuild = info.buildNumber.trim();
      final installed = currentBuild.isEmpty
          ? 'V$currentVersion'
          : 'V$currentVersion ($currentBuild)';

      if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
        return 'Installed $installed';
      }

      final decoded = (await _fetchNewestManifest(
        timeout: const Duration(seconds: 5),
      )).manifest;
      if (decoded == null) {
        return 'Installed $installed • Latest unavailable';
      }
      final latestVersion = decoded['version_name']?.toString().trim() ?? '';
      final latestBuild = decoded['build_number']?.toString().trim() ?? '';
      if (latestVersion.isEmpty && latestBuild.isEmpty) {
        return 'Installed $installed';
      }
      final latest = latestBuild.isEmpty
          ? 'V$latestVersion'
          : 'V$latestVersion ($latestBuild)';
      return 'Installed $installed • Latest $latest';
    } catch (error, stack) {
      logCaughtError('app_update_service', error, stack);
      return 'Version unavailable';
    }
  }


  /// V13: query every mirror and take the newest valid manifest, so a
  /// stale first mirror cannot hide a newer release. Mirrors are
  /// GitHub/Cloudflare only (no Vercel), and checks are throttled.
  static Future<({Map<String, dynamic>? manifest, bool abiMismatch})>
      _fetchNewestManifest({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    // V3-37: mirrors are tried sequentially; the atomic raw feed leads
    // and a valid manifest stops the search (no parallel triple fetch,
    // no no-cache header defeating the bucket).
    final bucket = DateTime.now().millisecondsSinceEpoch ~/ 300000;
    var abiMismatch = false;
    Map<String, dynamic>? best;
    var bestBuild = -1;
    // V2-32: check every mirror and keep the highest build_number; a
    // stale first mirror must not hide a newer release.
    for (final base in _manifestUrls) {
      try {
        final response = await http
            .get(
              Uri.parse('$base?t=$bucket'),
              headers: const {'Accept': 'application/json'},
            )
            .timeout(timeout);
        if (response.statusCode < 200 || response.statusCode >= 300) {
          continue;
        }
        final decoded = jsonDecode(response.body);
        if (decoded is! Map) continue;
        final candidate = Map<String, dynamic>.from(decoded);
        if (viewerReleaseAbiMismatch(candidate)) abiMismatch = true;
        if (validViewerRelease(candidate)) {
          final build =
              int.tryParse(candidate['build_number']?.toString() ?? '') ?? 0;
          if (build > bestBuild) {
            best = candidate;
            bestBuild = build;
          }
        }
      } catch (error, stack) {
        logCaughtError('app_update_service', error, stack);
        continue;
      }
    }
    return (manifest: best, abiMismatch: abiMismatch);
  }

  static Future<void> check(BuildContext context, {bool force = false}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    if (_checking) return;
    final last = _lastCheckAt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < _recheckInterval) {
      return;
    }
    _checking = true;
    try {
      await _check(context, force: force);
    } finally {
      _checking = false;
    }
  }

  static Future<void> _check(
    BuildContext context, {
    required bool force,
  }) async {

    await AnalyticsService.capture(
      'update check',
      properties: {'manual': force},
    );

    try {
      final info = await PackageInfo.fromPlatform();
      final currentBuild = int.tryParse(info.buildNumber) ?? 0;
      final fetched = await _fetchNewestManifest();
      final data = fetched.manifest;
      // Only a completed manifest fetch starts the 6h throttle; a failed
      // check (offline) may retry on the next resume.
      if (data != null) _lastCheckAt = DateTime.now();

      if (data == null) {
        await AnalyticsService.capture(
          'update check failed',
          properties: {'manual': force, 'reason': 'manifest_unavailable'},
        );
        if (force && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                fetched.abiMismatch
                    ? viewerText(
                        context,
                        'The latest update does not support this phone\u2019s CPU.',
                        'နောက်ဆုံး update က ဒီဖုန်း CPU ကို မထောက်ပံ့ပါ။',
                      )
                    : viewerText(context, 'Could not check for updates right now.', 'အခု update စစ်မရပါ။'),
              ),
            ),
          );
        }
        return;
      }

      final latestBuild =
          int.tryParse(data['build_number']?.toString() ?? '') ?? 0;
      // V-25: cache the manifest release notes for What's New even when
      // already on the latest build (previously a hardcoded stale list).
      final manifestNotes =
          sanitiseReleaseNotes(data['notes']?.toString() ?? '');
      if (manifestNotes.isNotEmpty) {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(whatsNewNotesPrefsKey, manifestNotes);
          await prefs.setString(whatsNewVersionPrefsKey,
              data['version_name']?.toString().trim() ?? '');
        } catch (error, stack) {
          logCaughtError('whats new notes cache', error, stack);
        }
      }
      if (latestBuild <= currentBuild && !force) return;

      final version = data['version_name']?.toString().trim().isNotEmpty == true
          ? data['version_name'].toString()
          : 'new version';
      final apkUrl = vpnFreeUpdateUrl(data['apk_url']?.toString().trim() ?? '');
      final apkSha256 = data['sha256']?.toString().trim().toLowerCase() ?? '';
      final notes = sanitiseReleaseNotes(data['notes']?.toString() ?? '');
      final sizeBytes = int.tryParse(data['size_bytes']?.toString() ?? '') ?? 0;
      final mandatory = mandatoryUpdateApplies(
        mandatoryFlag: data['mandatory'] == true,
        latestBuild: latestBuild,
        currentBuild: currentBuild,
      );
      final validHash = RegExp(r'^[0-9a-f]{64}$').hasMatch(apkSha256);

      if (apkUrl.isEmpty || !validHash) {
        await AnalyticsService.capture(
          'update check failed',
          properties: {
            'manual': force,
            'reason': apkUrl.isEmpty
                ? 'apk_url_missing'
                : 'apk_sha256_missing_or_invalid',
          },
        );
        if (force && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(viewerText(context, 'The update package could not be verified.', 'Update package ကို အတည်ပြုမရပါ။')),
            ),
          );
        }
        return;
      }
      if (!context.mounted) return;
      // V-29: per-version Later snooze (24h), mandatory/force bypass.
      if (!force && !mandatory && latestBuild > currentBuild) {
        try {
          final prefs = await SharedPreferences.getInstance();
          final snoozedBuild = prefs.getInt('nca_update_snooze_build');
          final snoozedUntil = prefs.getInt('nca_update_snooze_until_ms') ?? 0;
          if (snoozedBuild == latestBuild &&
              DateTime.now().millisecondsSinceEpoch < snoozedUntil) {
            return;
          }
        } catch (error, stack) {
          logCaughtError('update snooze read', error, stack);
        }
      }

      await AnalyticsService.capture(
        'update available',
        properties: {
          'manual': force,
          'current_build': currentBuild,
          'latest_build': latestBuild,
          'version': version,
          'mandatory': mandatory,
        },
      );

      // V3-8: mandatory loop — cancel/fail returns to this dialog;
      // Save/Share are not offered for mandatory updates.
      while (true) {
        ApkAction? chosen;
        await showDialog<void>(
        context: context,
        barrierDismissible: !mandatory,
        builder: (dialogContext) => PopScope(
          // Viewer-10: mandatory updates cannot be backed out of, and
          // the dialog explains why; optional ones dismiss normally.
          canPop: !mandatory,
          child: AlertDialog(
          icon: const Icon(Icons.system_update_alt_rounded),
          title: Text(
            'NCA $version${latestBuild > currentBuild ? ' available' : ''}',
          ),
          content: Text([
            if (sizeBytes > 0)
              viewerText(dialogContext,
                  'Download size · ${(sizeBytes / 1048576).toStringAsFixed(1)} MB',
                  'ဒေါင်းလုဒ် အရွယ်အစား · ${(sizeBytes / 1048576).toStringAsFixed(1)} MB'),
            if (mandatory)
              viewerText(dialogContext,
                  'This update is required to keep using NCA.',
                  'NCA ဆက်သုံးရန် ဒီ update လိုအပ်သည်။'),
            latestBuild <= currentBuild
                ? viewerText(dialogContext,
                    'This is the current published release.',
                    'ဒါက လက်ရှိ ထုတ်ပြီးသော version ဖြစ်သည်။')
                : notes.isEmpty
                ? viewerText(dialogContext,
                    'A newer version of NCA is ready. Update now?',
                    'NCA version အသစ် ရပါပြီ။ အခု update လုပ်မလား။')
                : notes,
          ].join('\n\n')),
          actions: [
            if (!mandatory)
              TextButton(
                onPressed: () async {
                  try {
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setInt('nca_update_snooze_build', latestBuild);
                    await prefs.setInt(
                        'nca_update_snooze_until_ms',
                        DateTime.now()
                            .add(const Duration(hours: 24))
                            .millisecondsSinceEpoch);
                  } catch (error, stack) {
                    logCaughtError('update snooze save', error, stack);
                  }
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                },
                child: Text(viewerText(dialogContext, 'Later', 'နောက်မှ')),
              ),
            if (!mandatory)
            PopupMenuButton<ApkAction>(
              tooltip: viewerText(dialogContext, 'More options', 'နောက်ထပ်'),
              onSelected: (action) {
                chosen = action;
                Navigator.pop(dialogContext);
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: ApkAction.save,
                  child: Text(viewerText(dialogContext,
                      'Download for later', 'နောက်မှ သုံးရန် ဒေါင်းလုဒ်')),
                ),
                PopupMenuItem(
                  value: ApkAction.share,
                  child: Text(viewerText(
                      dialogContext, 'Share update file', 'update ဖိုင် မျှဝေမယ်')),
                ),
              ],
            ),
            if (latestBuild > currentBuild)
              FilledButton.icon(
                onPressed: () {
                  AnalyticsService.capture(
                    'update accepted',
                    properties: {
                      'latest_build': latestBuild,
                      'version': version,
                    },
                  );
                  chosen = ApkAction.install;
                  Navigator.pop(dialogContext);
                },
                icon: const Icon(Icons.download_rounded),
                label: Text(viewerText(dialogContext, 'Update now', 'အခု update လုပ်မယ်')),
              ),
          ],
          ),
        ),
        );
        if (chosen == null || !context.mounted) break;
        final installed =
            await _download(context, apkUrl, apkSha256, action: chosen!);
        if (!mandatory || installed) break;
      }
    } catch (error, stack) {
      logCaughtError('app_update_service', error, stack);
      await AnalyticsService.capture(
        'update check failed',
        properties: {'manual': force, 'reason': 'unexpected_error'},
      );
      if (force && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(viewerText(context, 'Could not check for updates right now.', 'အခု update စစ်မရပါ။')),
          ),
        );
      }
    }
  }

  static Future<bool> _download(
    BuildContext context,
    String apkUrl,
    String apkSha256, {
    ApkAction action = ApkAction.install,
  }) async {
    if (_downloading || !context.mounted) return false;
    _downloading = true;
    final progress = ValueNotifier<double>(0);
    final cancellation = ApkDownloadCancellation();
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => PopScope(
        canPop: false,
        child: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (context, value, _) => AlertDialog(
            title: Text(viewerText(context, 'Downloading verified NCA APK', 'NCA APK ဒေါင်းလုဒ်လုပ်နေသည်')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(
                  value: value > 0 && value < 1 ? value : null,
                ),
                const SizedBox(height: 12),
                Text(
                  value < 0
                      // V14: unknown total: show bytes instead of a
                      // stuck "Starting" label.
                      ? '${(-value / 1048576).toStringAsFixed(1)} MB'
                      : value > 0
                      ? '${(value * 100).clamp(0, 100).toStringAsFixed(0)}%'
                      : viewerText(context, 'Starting download…', 'ဒေါင်းလုဒ် စတင်နေသည်…'),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: value >= 1 ? null : cancellation.cancel,
                child: Text(viewerText(context, 'Cancel download', 'ဒေါင်းလုဒ် ရပ်မယ်')),
              ),
            ],
          ),
        ),
      ),
    );
    unawaited(navigator.push(route));

    try {
      await AnalyticsService.capture('update download started');
      await downloadAndInstallApk(
        apkUrl,
        expectedSha256: apkSha256,
        action: action,
        cancellation: cancellation,
        sharePositionOrigin: const Rect.fromLTWH(0, 0, 1, 1),
        onProgress: (value) => progress.value = value,
      );
      await AnalyticsService.capture(
        'update download completed',
        properties: {'sha256_verified': true},
      );
      return true;
    } on ApkDownloadCancelled {
      await AnalyticsService.capture('update download cancelled');
    } catch (error) {
      final cause = error.toString().toLowerCase();
      final (reason, messageEn, messageMy) = switch (cause) {
        _ when cause.contains('abi_mismatch') => (
            'abi_mismatch', 'This APK does not support your phone’s CPU architecture.', 'ဒီ APK က ဒီဖုန်း CPU နှင့် မကိုက်ပါ။'),
        _ when cause.contains('signature_mismatch') => (
            'signature_mismatch', 'This APK is signed differently from the installed NCA app. Download the official NCA update.', 'ဒီ APK လက်မှတ် မတူပါ။ တရားဝင် NCA update ကို ဒေါင်းလုဒ်လုပ်ပါ။'),
        _ when cause.contains('package_mismatch') => (
            'package_mismatch', 'This update is for a different app. Download the NCA Viewer update.', 'ဒီ update က အခြား app အတွက်ဖြစ်သည်။ NCA Viewer update ကို ဒေါင်းလုဒ်လုပ်ပါ။'),
        _ when cause.contains('unsupported_android') => (
            'unsupported_android', 'This update requires a newer Android version.', 'ဒီ update အတွက် Android version အသစ် လိုသည်။'),
        _ when cause.contains('sha-256') || cause.contains('verified') => (
            'sha256_verification_failed', 'APK verification failed. Download it again.', 'APK အတည်ပြုမှု မအောင်မြင်ပါ။ ပြန်ဒေါင်းလုဒ်လုပ်ပါ။'),
        _ when cause.contains('incomplete') || cause.contains('empty') => (
            'incomplete_download', 'APK download was incomplete. Tap Retry to download it again.', 'APK ဒေါင်းလုဒ် မပြည့်စုံပါ။ Retry နှိပ်ပြီး ပြန်ဒေါင်းပါ။'),
        _ when cause.contains('installer') => (
            'installer_unavailable', 'Android could not open the installer. Check permission to install apps from this source.', 'Android installer ဖွင့်မရပါ။ app install ခွင့်ပြုချက် စစ်ပါ။'),
        _ => ('download_failed', 'Update download failed. Check your connection and try again.', 'Update ဒေါင်းလုဒ် မအောင်မြင်ပါ။ အင်တာနက် စစ်ပြီး ပြန်စမ်းပါ။'),
      };
      await AnalyticsService.capture('update download failed', properties: {'reason': reason});
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(viewerText(context, messageEn, messageMy)),
          action: SnackBarAction(label: viewerText(context, 'Retry', 'ပြန်စမ်းမယ်'), onPressed: () => check(context, force: true)),
        ));
      }
    } finally {
      // Close only this progress dialog, even if the app navigated meanwhile.
      if (route.isActive) navigator.removeRoute(route);
      progress.dispose();
      _downloading = false;
    }
    return false;
  }
}
