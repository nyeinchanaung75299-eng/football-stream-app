import 'services/error_logging.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'app_update_installer.dart';
import 'network_endpoints.dart';

/// Admin updates use their own manifest and package, never the Viewer APK.
class AdminUpdateService {
  static bool _checking = false;
  static bool _downloading = false;
  static bool _checkedAtStartup = false;

  // The GitHub Pages URL is not the published Admin manifest. Read the
  // canonical feed-branch file directly; avoid the former 404 first attempt.
  // Mirrors so a blocked GitHub does not block updates (A-33). The APK URL
  // and SHA-256 inside are still pinned/validated by validAdminRelease.
  static const _manifestUrls = [
    '$rawFeedBase/releases/admin-latest.json',
    '$cloudflarePublicBase/releases/admin-latest.json',
  ];
  static final _etags = <String, String>{};
  static DateTime? _lastAutomaticCheck;
  static Map<String, dynamic>? _cachedRelease;

  @visibleForTesting
  static List<String> get manifestUrls => _manifestUrls;
  static const _apkPath =
      '/nyeinchanaung75299-eng/football-stream-app/feed/public/releases/NCA-admin-arm64-v8a-latest.apk';

  @visibleForTesting
  static bool validAdminRelease(Map<String, dynamic> release) {
    final uri = Uri.tryParse(release['apk_url']?.toString() ?? '');
    final digest = (release['sha256'] ?? '').toString().trim().toLowerCase();
    return release['app'] == 'nca_admin' &&
        release['abi'] == 'arm64-v8a' &&
        uri?.scheme == 'https' &&
        uri?.host == 'raw.githubusercontent.com' &&
        uri?.path == _apkPath &&
        !uri!.hasQuery &&
        !uri.hasFragment &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(digest);
  }

  static Future<Map<String, dynamic>?> latest() async {
    for (final url in _manifestUrls) {
      try {
        final response = await http.get(Uri.parse(url), headers: {
          'Accept': 'application/json',
          if (_etags[url] != null) 'If-None-Match': _etags[url]!,
        }).timeout(const Duration(seconds: 8));
        if (response.statusCode == 304 && _cachedRelease != null) {
          return _cachedRelease;
        }
        if (response.statusCode != 200) continue;
        final data = jsonDecode(response.body);
        if (data is Map) {
          final release = Map<String, dynamic>.from(data);
          if (validAdminRelease(release)) {
            final etag = response.headers['etag'];
            if (etag != null) _etags[url] = etag;
            _cachedRelease = release;
            return release;
          }
        }
      } catch (error) { logCaughtError('admin update check', error); }
    }
    return _cachedRelease;
  }

  static Future<void> check(BuildContext context,
      {bool automatic = false, Map<String, dynamic>? preparedRelease}) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      if (!automatic && context.mounted) {
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(const SnackBar(
            content: Text('Admin APK updates are available on Android only.')));
      }
      return;
    }
    if (_checking || _downloading) return;
    if (automatic && _checkedAtStartup && _lastAutomaticCheck != null &&
        DateTime.now().difference(_lastAutomaticCheck!) < const Duration(hours: 6)) return;
    _checking = true;
    try {
      final info = await PackageInfo.fromPlatform();
      final installed = int.tryParse(info.buildNumber) ?? 0;
      final release = preparedRelease ?? await latest();
      if (automatic && release != null) {
        _checkedAtStartup = true;
        _lastAutomaticCheck = DateTime.now();
      }
      if (!context.mounted) return;
      if (release == null) {
        if (!automatic) {
          _notice(context,
              'No Admin update is published yet, or the release feed is unavailable.');
        }
        return;
      }
      if (!validAdminRelease(release)) {
        if (!automatic) {
          _notice(context,
              'Admin update manifest is invalid. No APK was installed.');
        }
        return;
      }
      final nextBuild =
          int.tryParse(release['build_number']?.toString() ?? '') ?? 0;
      if (nextBuild <= installed && automatic) return;
      final version = (release['version_name'] ?? 'new version').toString();
      final accepted = await showDialog<ApkAction>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('NCA Admin $version'),
          content: Text(nextBuild <= installed
              ? 'Already on the latest Admin build ($installed). Save/Share below copies the current published APK.'
              : 'Admin build $nextBuild. The APK will be verified before Install, Save or Share.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Not now')),
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, ApkAction.save),
                child: Text(nextBuild <= installed ? 'Save current APK' : 'Save APK')),
            TextButton(
                onPressed: () => Navigator.pop(dialogContext, ApkAction.share),
                child: Text(nextBuild <= installed ? 'Share current APK' : 'Share APK')),
            if (nextBuild > installed)
              FilledButton(
                  onPressed: () =>
                      Navigator.pop(dialogContext, ApkAction.install),
                  child: const Text('Update')),
          ],
        ),
      );
      if (accepted == null || !context.mounted || _downloading) return;
      _downloading = true;
      final progress = ValueNotifier<double>(0);
      var cancelled = false;
      final navigator = Navigator.of(context, rootNavigator: true);
      final route = DialogRoute<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: const Text('Downloading verified Admin APK'),
            content: ValueListenableBuilder<double>(
              valueListenable: progress,
              builder: (_, value, __) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LinearProgressIndicator(
                      value: value > 0 && value < 1 ? value : null),
                  const SizedBox(height: 10),
                  Text(value > 0
                      ? '${(value * 100).toStringAsFixed(0)}%'
                      : 'Connecting…'),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => cancelled = true,
                child: const Text('Cancel download'),
              ),
            ],
          ),
        ),
      );
      unawaited(navigator.push(route));
      try {
        await downloadAndInstallApk(release['apk_url'].toString(),
            expectedSha256: release['sha256'].toString(),
            action: accepted,
            sharePositionOrigin: const Rect.fromLTWH(0, 0, 1, 1),
            isCancelled: () => cancelled,
            onProgress: (value) => progress.value = value);
      } catch (error) {
        if (context.mounted) {
          final cause = error.toString().toLowerCase();
          final message = switch (cause) {
            _ when cause.contains('abi_mismatch') => 'This Admin APK does not support your phone’s CPU architecture.',
            _ when cause.contains('signature_mismatch') => 'The update is signed differently from the installed NCA Admin app. Download the official Admin update.',
            _ when cause.contains('package_mismatch') => 'This update is for a different app. Download the NCA Admin update.',
            _ when cause.contains('unsupported_android') => 'This update requires a newer Android version.',
            _ when cause.contains('sha-256') || cause.contains('verified') =>
              'Admin APK verification failed. Download it again.',
            _ when cause.contains('incomplete') || cause.contains('empty') =>
              'Admin APK download was incomplete. Download it again.',
            _ when cause.contains('installer') =>
              'Android could not open the installer. Check permission to install apps from this source.',
            _ => 'Could not download the Admin APK. Check your connection and try again.',
          };
          _notice(context, message);
        }
      } finally {
        if (route.isActive) navigator.removeRoute(route);
        progress.dispose();
        _downloading = false;
      }
    } catch (error, stack) {
      logCaughtError('admin update service', error, stack);
      if (!automatic && context.mounted) {
        _notice(context, 'Could not check Admin updates. Try again later.');
      }
    } finally {
      _checking = false;
    }
  }

  static void _notice(BuildContext context, String message) =>
      (ScaffoldMessenger.of(context)..hideCurrentSnackBar())
          .showSnackBar(SnackBar(content: Text(message)));
}
