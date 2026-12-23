import '../services/admin_identity.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import '../analytics_service.dart';
import '../backend_endpoint.dart';
import 'dashboard_page.dart';
import '../services/admin_auth_feedback.dart';
import '../services/admin_web_source_cache.dart';
import '../services/admin_private_route_guard.dart';
import '../services/tv_schedule_service.dart';
import 'login_page.dart';

enum _AdminAccess { allowed, denied, failed }

class AuthGate extends StatefulWidget {
  const AuthGate({super.key});

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  String? _checkedUserId;
  String? _cacheBoundUser;
  Future<_AdminAccess>? _accessFuture;
  StreamSubscription<String?>? _authChanges;
  String? _observedUserId;
  String? _verificationMessage;
  DateTime? _checkedAt;
  Timer? _recheckTimer;
  bool _deniedSignOutStarted = false;
  _AdminAccess? _lastAccess;
  String? _lastAccessUserId;
  int _verificationGeneration = 0;

  @override
  void initState() {
    super.initState();
    // Android also keeps pushed pages mounted above the AuthGate root.
    // Observe identity transitions on every platform, not only the browser.
    _observedUserId = AdminIdentity.userId;
    _recheckTimer = Timer.periodic(const Duration(minutes: 10), (_) {
      final userId = AdminIdentity.userId;
      if (mounted && userId != null) _retry(userId);
    });
    _authChanges = AdminIdentity.identityChanges.listen((userId) {
      if (!mounted) return;
      if (userId == _observedUserId) {
        // Token refresh for the same user: recheck if stale (A-37).
        if (userId != null &&
            (_checkedAt == null ||
                DateTime.now().difference(_checkedAt!) >
                    const Duration(minutes: 10))) {
          _retry(userId);
        }
        return;
      }

      // AuthGate is the first Navigator route. Rebuilding its LoginPage
      // cannot hide any private route previously pushed above that route.
      // Invalidate cache/session state immediately, then close ALL private
      // routes (including picker pages and dialogs) after this frame.
      _observedUserId = userId;
      _verificationGeneration++;
      _verificationMessage = null;
      _bindWebCache(userId);
      _checkedUserId = null;
      _accessFuture = null;
      _lastAccess = null;
      _lastAccessUserId = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        closeAdminPrivateRoutes(context);
      });
    });
  }

  @override
  void dispose() {
    _recheckTimer?.cancel();
    _authChanges?.cancel();
    super.dispose();
  }

  // Account switch, explicit logout and expired sessions always drop the
  // private in-memory provider cache and shared guide, including in-flight
  // results that might otherwise leak into another Admin's tab.
  void _bindWebCache(String? userId) {
    // All platforms: Android account switch must drop caches too (A-14).
    if (_cacheBoundUser == userId) return;
    _cacheBoundUser = userId;
    AdminWebSourceCache.bindUser(userId);
    TvScheduleService.invalidateShared();
  }

  Future<_AdminAccess> _checkAccess(String userId, int generation) async {
    _verificationMessage = null;
    final route = Uri.tryParse(selectedBackend ?? '')?.host;
    for (var attempt = 1; attempt <= 2; attempt++) {
      if (!mounted || AdminIdentity.userId != userId) {
        return _AdminAccess.failed;
      }
      final watch = Stopwatch()..start();
      _AdminAccess result;
      int? status;
      var retry = false;
      var stage = 'session';
      try {
        final allowed = await (() async {
          if (!AdminIdentity.firebaseEnabled &&
              await AdminIdentity.accessToken() == null) {
            throw const AuthException('Session unavailable', statusCode: '401');
          }
          stage = 'admin_role';
          return AdminIdentity.isAdmin(userId);
        })().timeout(const Duration(seconds: 8));
        result = allowed
            ? _AdminAccess.allowed
            : _AdminAccess.denied;
        status = 200;
      } catch (error) {
        result = _AdminAccess.failed;
        status = adminAuthHttpStatus(error);
        retry = isTransientAdminAuthError(error);
        if (generation == _verificationGeneration) {
          _verificationMessage = switch (status) {
          401 => 'Session rejected (AUTH-401). Sign in again.',
          403 => 'Admin permission check denied (ROLE-403).',
          final code? => 'Admin verification service could not respond (HTTP ' + code.toString() + ').',
          _ when stage == 'session' => 'Could not verify this sign-in session (AUTH-NET).',
          _ when AdminIdentity.firebaseEnabled =>
            'Could not verify Admin access with Firebase. Tap Retry.',
            _ => 'Could not reach Admin verification (ROLE-NET). Tap Retry.',
          };
        }
      }

      if (!mounted || AdminIdentity.userId != userId) {
        return _AdminAccess.failed;
      }
      unawaited(
        AnalyticsService.capture(
          'admin access checked',
          properties: {
            'stage': stage,
            'result': result.name,
            'attempt': attempt,
            'duration_ms': watch.elapsedMilliseconds,
            if (route != null && route.isNotEmpty) 'route': route,
            if (status != null) 'http_status': status,
          },
        ),
      );
      if (!retry || attempt == 2) return result;
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    return _AdminAccess.failed;
  }

  void _ensureCheck(String userId) {
    if (_checkedUserId == userId &&
        _accessFuture != null &&
        _checkedAt != null &&
        DateTime.now().difference(_checkedAt!) <
            const Duration(minutes: 10)) {
      return;
    }
    _checkedUserId = userId;
    _checkedAt = DateTime.now();
    _deniedSignOutStarted = false;
    // A2-2: capture generation+userId; a stale check for a previous
    // account must never sign out the current (allowed) session.
    final generation = ++_verificationGeneration;
    _accessFuture = _checkAccess(userId, generation).then((result) {
      final stillCurrent = generation == _verificationGeneration &&
          AdminIdentity.userId == userId &&
          _observedUserId == userId;
      if (!stillCurrent) return result;
      _lastAccess = result;
      _lastAccessUserId = userId;
      if (result == _AdminAccess.denied && !_deniedSignOutStarted) {
        _deniedSignOutStarted = true;
        unawaited(AdminIdentity.signOut());
      }
      return result;
    });
  }

  void _retry(String userId) {
    if (!mounted) return;
    setState(() {
      _checkedUserId = null;
      _checkedAt = null;
      _ensureCheck(userId);
    });
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<String?>(
      stream: AdminIdentity.identityChanges,
      builder: (context, snapshot) {
        final userId = AdminIdentity.userId;
        if (userId == null) {
          _bindWebCache(null);
          _checkedUserId = null;
          _accessFuture = null;
          _lastAccess = null;
          _lastAccessUserId = null;
          return const LoginPage();
        }

        _bindWebCache(userId);
        _ensureCheck(userId);

        return FutureBuilder<_AdminAccess>(
          key: ValueKey(userId),
          future: _accessFuture,
          builder: (context, accessSnapshot) {
            if (accessSnapshot.connectionState != ConnectionState.done) {
              // A3-2: background recheck must not unmount Dashboard.
              if (_lastAccess == _AdminAccess.allowed &&
                  _lastAccessUserId == userId) {
                return DashboardPage(key: ValueKey('admin-session-$userId'));
              }
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            }

            if (accessSnapshot.data == _AdminAccess.allowed) {
              return DashboardPage(key: ValueKey('admin-session-$userId'));
            }

            final lookupFailed =
                accessSnapshot.data == _AdminAccess.failed ||
                accessSnapshot.hasError;
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.admin_panel_settings_outlined, size: 48),
                      const SizedBox(height: 14),
                      SelectableText(
                        lookupFailed
                            ? (_verificationMessage ?? 'Could not verify Admin access. Tap Retry to check again.')
                            : 'This account does not have Admin access.',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 14),
                      if (lookupFailed)
                        FilledButton.icon(
                          onPressed: () => _retry(userId),
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Retry'),
                        ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () =>
                            AdminIdentity.signOut(),
                        child: const Text('Sign out'),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
