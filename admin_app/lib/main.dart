import 'dart:ui';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:flutter/foundation.dart';
import 'services/admin_identity.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'analytics_service.dart';
import 'backend_endpoint.dart';
import 'network_endpoints.dart';
import 'app_theme.dart';
import 'admin_settings.dart';
import 'screens/auth_gate.dart';
import 'services/error_logging.dart';
import 'screens/startup_gate.dart';
import 'theme_controller.dart';

class _StableAdminSessionStorage extends LocalStorage {
  static const _sessionKey = 'nca_admin_auth_session_v1';

  // Supabase's default Flutter auth storage key is derived from the client
  // URL. This app can start through either the direct project URL or one of
  // the VPN-free relay hostnames, so migrate sessions saved under the common
  // legacy/default keys into one endpoint-independent key.
  static const _legacyKeys = <String>[
    'sb-woggzixprvyjnfjzsglz-auth-token',
    'sb-supabase-api-auth-token',
    'SUPABASE_PERSIST_SESSION_KEY',
  ];

  late SharedPreferences _preferences;

  @override
  Future<void> initialize() async {
    _preferences = await SharedPreferences.getInstance();
    final current = _preferences.getString(_sessionKey);
    if (current == null || current.isEmpty) {
      for (final key in _legacyKeys) {
        final value = _preferences.getString(key);
        if (value == null || value.isEmpty) continue;
        await _preferences.setString(_sessionKey, value);
        break;
      }
    }
    // A-28: never keep duplicate refresh-token copies under legacy keys.
    for (final key in _legacyKeys) {
      await _preferences.remove(key);
    }
  }

  @override
  Future<bool> hasAccessToken() async {
    final value = _preferences.getString(_sessionKey);
    return value != null && value.isNotEmpty;
  }

  @override
  Future<String?> accessToken() async => _preferences.getString(_sessionKey);

  @override
  Future<void> persistSession(String persistSessionString) async {
    await _preferences.setString(_sessionKey, persistSessionString);
  }

  @override
  Future<void> removePersistedSession() async {
    await _preferences.remove(_sessionKey);
    for (final key in _legacyKeys) {
      await _preferences.remove(key);
    }
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // A-13: do not block the first frame on the VPN signal.
  runApp(const FootballAdminApp());
  unawaited(VpnRoute.initialize());
  unawaited(_loadTheme());
  unawaited(AdminSettings.instance.load().catchError(
      (Object e, StackTrace s) => logCaughtError('admin settings load', e, s)));
  unawaited(AnalyticsService.initialize());
}

Future<void> _loadTheme() async {
  try {
    await AppThemeController.instance.load();
  } catch (error, stackTrace) {
    logCaughtError('admin theme load', error, stackTrace);
  }
}

Future<void>? _backendInitialization;

bool _backendIsInitialized() {
  try {
    Supabase.instance.client;
    return true;
  } catch (error, stack) {
    logCaughtError('main', error, stack);
    return false;
  }
}

Future<void> _initializeBackend() =>
    _backendInitialization ??= _initializeBackendOnce();

Future<void> _initializeBackendOnce() async {
  const directUrl = supabaseDirectBase;
  const anonKey = viewerPublicApiKey; // single source (A-28)
  try {
    await AdminIdentity.initialize();
    if (AdminIdentity.firebaseEnabled && !kIsWeb &&
        defaultTargetPlatform == TargetPlatform.android) {
      final previousFlutterError = FlutterError.onError;
      final previousPlatformError = PlatformDispatcher.instance.onError;
      FlutterError.onError = (details) {
        previousFlutterError?.call(details);
        unawaited(FirebaseCrashlytics.instance.recordFlutterFatalError(details));
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        unawaited(FirebaseCrashlytics.instance.recordError(error, stack, fatal: true));
        return previousPlatformError?.call(error, stack) ?? true;
      };
    }
    // Remember only a previously verified Auth route. Each startup still
    // re-probes it; a stale VPN/network path cannot bypass the health check.
    await VpnRoute.ready.timeout(const Duration(milliseconds: 400),
        onTimeout: () {});
    final routeKey = 'nca_admin_auth_route_${VpnRoute.active}';
    SharedPreferences? preferences;
    String? preferred;
    try {
      preferences = await SharedPreferences.getInstance();
      preferred = preferences.getString(routeKey);
    } catch (error, stack) {
      logCaughtError('main', error, stack);
      // Private storage might be unavailable; connection still proceeds.
    }
    final url = AdminIdentity.firebaseEnabled ? directUrl : await resolveSupabaseUrl(
      directUrl: directUrl,
      publishableKey: anonKey,
      preferredBase: preferred,
    );
    await Supabase.initialize(
      url: url,
      anonKey: anonKey,
      accessToken: AdminIdentity.firebaseEnabled ? () => AdminIdentity.accessToken() : null,
      authOptions: FlutterAuthClientOptions(
        localStorage: _StableAdminSessionStorage(),
      ),
    );
    if (preferences != null) {
      try {
        unawaited(preferences.setString(routeKey, url).catchError(
            (Object e, StackTrace s) {
          logCaughtError('admin auth route save', e, s);
          return false;
        }));
      } catch (error, stack) {
        logCaughtError('main', error, stack);
        // A storage failure must not delay a verified Admin Auth route.
      }
    }
  } catch (error, stack) {
    logCaughtError('main', error, stack);
    // Some SDK failures happen after the client is constructed (for example,
    // a stored session cannot be restored over the current network). Let the
    // AuthGate recover through its login flow instead of retrying initialization.
    if (_backendIsInitialized()) return;
    // A genuine completed failure can be retried. A UI timeout does not reach
    // this branch, so the same in-flight initialization remains memoized.
    _backendInitialization = null;
    rethrow;
  }
}

class FootballAdminApp extends StatelessWidget {
  const FootballAdminApp({super.key});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        AppThemeController.instance,
        AdminSettings.instance.compact,
      ]),
      builder: (context, _) {
        return ValueListenableBuilder<bool>(
          valueListenable: AnalyticsService.readyListenable,
          builder: (context, analyticsReady, _) => MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'NCA Admin',
          theme: AppTheme.light(compact: AdminSettings.instance.compact.value),
          darkTheme: AppTheme.dark(compact: AdminSettings.instance.compact.value),
          themeMode: AppThemeController.instance.mode,
          navigatorObservers: analyticsReady ? [PosthogObserver()] : const [],
          builder: (context, child) =>
              ValueListenableBuilder<double>(
            valueListenable: AdminSettings.instance.fontScale,
            builder: (context, fontScale, _) =>
                MediaQuery.withClampedTextScaling(
              minScaleFactor: AppTheme.minTextScale * fontScale,
              maxScaleFactor: AppTheme.maxTextScale * fontScale,
              child: child ?? const SizedBox.shrink(),
            ),
          ),
          home: const StartupGate(
              initialize: _initializeBackend, child: AuthGate()),
          ),
        );
      },
    );
  }
}
