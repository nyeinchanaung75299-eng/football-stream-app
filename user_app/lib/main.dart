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
import 'viewer_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // V3-9: VPN detection must not block the first frame.
  unawaited(VpnRoute.initialize().catchError((Object e, StackTrace s) { logCaughtError('vpn route init', e, s); }));
  // V3-9/V3-59: preload local prefs (theme/language/route) before the
  // first frame, bounded so a slow store cannot stall startup.
  await Future.wait([
    _loadTheme(),
    ViewerLanguageController.instance.load(),
    restorePersistedPublicApiBase(),
    viewerConnectivityState(),
    ViewerPreferences.instance.load(),
  ]).timeout(const Duration(milliseconds: 400), onTimeout: () => []);
  final backendReady = _initializeBackend();
  runApp(FootballViewerApp(backendReady: backendReady));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(ViewerNotifications.instance.initialize(backendReady).catchError((Object e, StackTrace s) { logCaughtError('viewer notifications init', e, s); }));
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
    await Supabase.initialize(url: url, publishableKey: anonKey);
  } catch (error, stack) {
      logCaughtError('main', error, stack);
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

class _ScaledTextScaler extends TextScaler {
  const _ScaledTextScaler(this._base, this._factor);
  final TextScaler _base;
  final double _factor;
  @override
  double scale(double fontSize) => _base.scale(fontSize) * _factor;
  @override
  double get textScaleFactor => _base.textScaleFactor * _factor;
}

class FootballViewerApp extends StatelessWidget {
  const FootballViewerApp({super.key, this.backendReady});

  final Future<void>? backendReady;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge(
          [AppThemeController.instance, ViewerLanguageController.instance, ViewerPreferences.instance]),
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
          // B1#14 font scale + F3#62/#63 low-end/reduced-motion: applied
          // over the system settings, never replacing them.
          builder: (context, child) {
            final prefs = ViewerPreferences.instance;
            final media = MediaQuery.of(context);
            return MediaQuery(
              data: media.copyWith(
                // V2-3: wrap the system scaler so nonlinear (Android 14+)
                // scaling is preserved instead of collapsing to linear.
                textScaler: _ScaledTextScaler(media.textScaler, prefs.fontScale),
                disableAnimations: media.disableAnimations ||
                    prefs.reducedMotion ||
                    prefs.lowEndMode,
              ),
              child: child ?? const SizedBox.shrink(),
            );
          },
          // V16: no automatic screen-view tracking; explicit events only.
          home: ViewerTabsPage(backendReady: backendReady,
            initialMatchId: Uri.base.queryParameters['match'] ?? Uri.base.queryParameters['channel']),
        );
      },
    );
  }
}
