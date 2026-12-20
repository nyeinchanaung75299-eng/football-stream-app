import 'package:flutter/material.dart';

/// Fallback for platforms with neither dart:io nor web interop.
class SourcePlayerFrame extends StatelessWidget {
  const SourcePlayerFrame({super.key, required this.sourceUrl});

  final Uri sourceUrl;

  @override
  Widget build(BuildContext context) => const Center(
    child: Text(
      'Pop-up-restricted playback is available in NCA Admin on Android, iOS and Web. '
      'Use Open Original Player on other platforms.',
      textAlign: TextAlign.center,
    ),
  );
}
