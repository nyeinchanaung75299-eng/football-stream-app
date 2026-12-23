import 'package:flutter/foundation.dart';
import '../services/error_logging.dart';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../admin_update_service.dart';

/// Shows the runtime-reported app version, not a hard-coded release number.
/// Release APK build numbers differ from pubspec due to split ABI offsets.
class AdminVersionDialog extends StatelessWidget {
  const AdminVersionDialog({
    super.key,
    required this.version,
    required this.buildNumber,
    this.isWeb = false,
    this.latest,
    this.onUpdate,
  });

  final String version;
  final String buildNumber;
  final bool isWeb;
  final Future<Map<String, dynamic>?>? latest;
  final ValueChanged<Map<String, dynamic>>? onUpdate;

  @override
  Widget build(BuildContext context) => FutureBuilder<Map<String, dynamic>?>(
        future: latest,
        builder: (context, snapshot) {
          final release = snapshot.data;
          final latestBuild = int.tryParse('${release?['build_number']}') ?? 0;
          final available = latestBuild > (int.tryParse(buildNumber) ?? 0);
          return AlertDialog(
            title: const Text('NCA Admin · App Version'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(isWeb
                    ? 'Web version: $version'
                    : 'Installed version: $version'),
                const SizedBox(height: 8),
                Text('Build number: $buildNumber'),
                const SizedBox(height: 10),
                if (latest == null && !isWeb)
                  const Text('Admin releases are separate from Viewer releases.'),
                if (latest != null)
                  Text(snapshot.connectionState == ConnectionState.waiting
                      ? 'Latest version: Checking…'
                      : release == null
                          ? 'Latest version: Unavailable'
                          : "Latest version: ${release['version_name']} ($latestBuild)"),
              ],
            ),
            actions: [
              if (available && release != null && onUpdate != null)
                FilledButton(
                    onPressed: () => onUpdate!(release),
                    child: const Text('Update')),
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Close'),
              ),
            ],
          );
        },
      );
}

Future<void> showAdminVersionDialog(BuildContext context) async {
  try {
    final info = await PackageInfo.fromPlatform();
    if (!context.mounted) return;
    final latest = !kIsWeb && defaultTargetPlatform == TargetPlatform.android
        ? AdminUpdateService.latest()
        : null;
    final selected = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialogContext) => AdminVersionDialog(
        version: info.version,
        buildNumber: info.buildNumber,
        isWeb: kIsWeb,
        latest: latest,
        onUpdate: (release) => Navigator.pop(dialogContext, release),
      ),
    );
    if (selected != null && context.mounted) {
      await AdminUpdateService.check(context, preparedRelease: selected);
    }
  } catch (error, stack) {
    logCaughtError('admin version dialog', error, stack);
    if (context.mounted) {
      (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
        const SnackBar(
          content: Text('Could not read this installation\'s version.'),
        ),
      );
    }
  }
}
