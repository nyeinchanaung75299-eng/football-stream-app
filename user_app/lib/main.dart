import 'viewer_notifications.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'analytics_service.dart';
import 'backend_endpoint.dart';
import 'network_endpoints.dart';
import 'error_logging.dart';
import 'app_theme.dart';
import 'screens/viewer_tabs_page.dart';
import 'network_endpoints.dart';
import 'theme_controller.dart';
import 'viewer_language.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final backendReady = _initializeBackend();
  runApp(FootballViewerApp(backendReady: backendReady));

  // Render the app before optional network/storage setup finishes.
  unawaited(_loadTheme());
  unawaited(restorePersistedPublicApiBase());
  unawaited(ViewerLanguageController.instance.load());
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(ViewerNotifications.instance.initialize(backendReady).catchError((Object _) {}));
    unawaited(AnalyticsService.initialize());
  });
}

Future<void> _initializeBackend() async {
  const directUrl = supabaseDirectBase;
  const anonKey = 'sb_publishable_ka-rZxHdJUMYng6WJDDQUg_ZcWZJl3O';

  try {
    final url = await resolveSupabaseUrl(
      directUrl: directUrl,
      publishableKey: anonKey,
    );
    await Supabase.initialize(url: url, anonKey: anonKey);
  } catch (_) {
    // Supabase is optional for Viewer startup. Cloudflare/Vercel fallbacks
    // keep the public match list usable on restricted networks.
  }
}

Future<void> _loadTheme() async {
  try {
    await AppThemeController.instance.load();
  } catch (error, stackTrace) {
    logCaughtError('viewer theme load', error, stackTrace);
  }
}

class FootballViewerApp extends StatelessWidget {
  const FootballViewerApp({super.key, this.backendReady});

  final Future<void>? backendReady;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(
          [AppThemeController.instance, ViewerLanguageController.instance]),
      builder: (context, _) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'NCA',
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          locale: ViewerLanguageController.instance.locale,
          supportedLocales: const [Locale('en'), Locale('my', 'MM')],
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: AppThemeController.instance.mode,
          navigatorObservers: [PosthogObserver()],
          home: ViewerTabsPage(backendReady: backendReady,
            initialMatchId: Uri.base.queryParameters['match']),
        );
      },
    );
  }
}
