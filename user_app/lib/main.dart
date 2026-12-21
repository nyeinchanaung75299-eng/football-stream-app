import 'viewer_notifications.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'analytics_service.dart';
import 'backend_endpoint.dart';
import 'network_endpoints.dart';
import 'error_logging.dart';
import 'app_theme.dart';
import 'screens/viewer_tabs_page.dart';
import 'theme_controller.dart';
import 'viewer_connectivity.dart';
import 'viewer_language.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // V3-9: VPN detection must not block the first frame.
  unawaited(VpnRoute.initialize().catchError((Object _) {}));
  // V3-9/V3-59: preload local prefs (theme/language/route) before the
  // first frame, bounded so a slow store cannot stall startup.
  await Future.wait([
    _loadTheme(),
    ViewerLanguageController.instance.load(),
    restorePersistedPublicApiBase(),
    viewerConnectivityState(),
  ]).timeout(const Duration(milliseconds: 400), onTimeout: () => []);
  final backendReady = _initializeBackend();
  runApp(FootballViewerApp(backendReady: backendReady));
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
          // V16: no automatic screen-view tracking; explicit events only.
          home: ViewerTabsPage(backendReady: backendReady,
            initialMatchId: Uri.base.queryParameters['match']),
        );
      },
    );
  }
}
