import '../services/admin_identity.dart';
import '../services/error_logging.dart';
import '../widgets/admin_feedback.dart';
import 'dart:async';

import 'package:flutter/material.dart';

import '../analytics_service.dart';
import '../backend_endpoint.dart';
import '../services/admin_auth_feedback.dart';
import '../widgets/theme_mode_button.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.connecting = false});

  /// The first-frame login shell is disabled until Auth SDK setup finishes.
  final bool connecting;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final email = TextEditingController();
  final password = TextEditingController();
  bool loading = false;
  bool hidePassword = true;
  String? signInError;
  String? emailError;
  String? passwordError;
  bool _slowSignIn = false;
  int _generation = 0;
  int _cancelledGeneration = -1;
  bool _resetting = false;

  @override
  void dispose() {
    email.dispose();
    password.clear();
    password.dispose();
    super.dispose();
  }

  Future<void> login() async {
    if (loading || widget.connecting) return;
    final address = email.text.trim();
    final secret = password.text;
    setState(() {
      emailError = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(address)
          ? null : 'Enter a valid admin email.';
      passwordError = secret.isEmpty ? 'Enter your password.' : null;
    });
    if (emailError != null || passwordError != null) return;

    final generation = ++_generation;
    setState(() {
      loading = true;
      _slowSignIn = false;
      signInError = null;
    });
    final watch = Stopwatch()..start();
    final slow = Timer(const Duration(seconds: 8), () {
      if (mounted && generation == _generation) {
        setState(() => _slowSignIn = true);
      }
    });
    final route = Uri.tryParse(selectedBackend ?? '')?.host;
    unawaited(AnalyticsService.capture('admin login attempted'));
    try {
      final signInFuture = AdminIdentity.signIn(address, secret);
      // A3-5: late success after cancel/timeout signs out ONLY if no newer
      // attempt has started (never kill a newer session).
      unawaited(signInFuture.then((_) async {
        if (_cancelledGeneration == generation && _generation == generation + 1) {
          await AdminIdentity.signOut();
        }
      }, onError: (_) {}));
      await signInFuture.timeout(const Duration(seconds: 45));
      if (generation != _generation) return;
      password.clear();
      unawaited(
        AnalyticsService.capture(
          'admin password verified',
          properties: {
            'stage': 'password',
            'duration_ms': watch.elapsedMilliseconds,
            if (route != null && route.isNotEmpty) 'route': route,
          },
        ),
      );
    } catch (error) {
      if (error is TimeoutException && generation == _generation) {
        // Deterministic: timed-out attempt is cancelled; late success is
        // signed out by the handler above unless a newer attempt started.
        _cancelledGeneration = generation;
        _generation++;
      }
      if (generation != _generation) {
        // A2-32: cancelled/superseded attempt must not touch UI state
        // owned by a newer attempt. Timeout message only when this
        // attempt itself timed out (generation was just bumped above).
        if (error is TimeoutException && mounted && !loading) {
          setState(() => signInError = 'Sign-in timed out. Try again.');
        }
        return;
      }
      password.clear();
      final issue = classifySignInError(error);
      final status = adminAuthHttpStatus(error);
      unawaited(
        AnalyticsService.capture(
          'admin login failed',
          properties: {
            'stage': 'password',
            'reason': issue.name,
            'duration_ms': watch.elapsedMilliseconds,
            if (route != null && route.isNotEmpty) 'route': route,
            if (status != null) 'http_status': status,
          },
        ),
      );
      if (mounted) setState(() => signInError = issue.message);
    } finally {
      slow.cancel();
      if (mounted && generation == _generation) {
        setState(() => loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      body: AdminMaxWidth(child: SafeArea(
        child: Stack(
          children: [
            Positioned(top: 8, right: 8, child: const ThemeModeButton()),
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(22),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 430),
                  child: Card(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(28),
                      side: BorderSide(
                        color: colors.outlineVariant.withValues(alpha: .55),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 30, 24, 24),
                      child: AutofillGroup(child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 76,
                            height: 76,
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  colors.primary,
                                  colors.primaryContainer,
                                ],
                              ),
                              borderRadius: BorderRadius.circular(24),
                            ),
                            alignment: Alignment.center,
                            child: Icon(
                              Icons.sports_soccer_rounded,
                              size: 42,
                              color: colors.onPrimary,
                            ),
                          ),
                          const SizedBox(height: 20),
                          const Text(
                            'Football Admin',
                            style: TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w900,
                              letterSpacing: -.5,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Manage live matches, stream links and highlights.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              height: 1.4,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          if (widget.connecting) ...[
                            const SizedBox(height: 12),
                            const Text(
                              'Connecting…',
                              style: TextStyle(fontSize: 12),
                            ),
                          ],
                          const SizedBox(height: 28),
                          TextField(
                            controller: email,
                            enabled: !widget.connecting && !loading,
                            keyboardType: TextInputType.emailAddress,
                            textInputAction: TextInputAction.next,
                            autofillHints: const [AutofillHints.username, AutofillHints.email],
                            autocorrect: false,
                            onChanged: (_) {
                              if (emailError != null) setState(() => emailError = null);
                            },
                            decoration: InputDecoration(
                              labelText: 'Admin email *',
                              errorText: emailError,
                              prefixIcon: const Icon(Icons.alternate_email_rounded),
                            ),
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: password,
                            enabled: !widget.connecting && !loading,
                            autofillHints: const [AutofillHints.password],
                            textInputAction: TextInputAction.done,
                            obscureText: hidePassword,
                            autocorrect: false,
                            enableSuggestions: false,
                            onChanged: (_) {
                              if (passwordError != null) setState(() => passwordError = null);
                            },
                            onSubmitted: (_) => loading ? null : login(),
                            decoration: InputDecoration(
                              labelText: 'Password *',
                              errorText: passwordError,
                              prefixIcon: const Icon(
                                Icons.lock_outline_rounded,
                              ),
                              suffixIcon: IconButton(
                                tooltip: hidePassword ? 'Show password' : 'Hide password',
                                onPressed: () => setState(
                                  () => hidePassword = !hidePassword,
                                ),
                                icon: Icon(
                                  hidePassword
                                      ? Icons.visibility_off_rounded
                                      : Icons.visibility_rounded,
                                ),
                              ),
                            ),
                          ),
                          if (signInError case final message?) ...[
                            const SizedBox(height: 12),
                            Semantics(
                              liveRegion: true,
                              child: Text(
                                message,
                                style: TextStyle(color: colors.error),
                              ),
                            ),
                          ],
                          if (loading && _slowSignIn) Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Semantics(liveRegion: true, child: const Text('Still connecting…')),
                          ),
                          const SizedBox(height: 20),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: (loading || widget.connecting)
                                  ? null
                                  : login,
                              icon: loading
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.login_rounded),
                              label: Text(
                                widget.connecting
                                    ? 'Please wait…'
                                    : loading
                                    ? 'Signing in…'
                                    : signInError == null
                                    ? 'Sign in'
                                    : 'Try again',
                              ),
                            ),
                          ),
                          if (loading)
                            TextButton(
                              onPressed: () => setState(() {
                                _cancelledGeneration = _generation;
                                _generation++;
                                loading = false;
                                _slowSignIn = false;
                              }),
                              child: const Text('Cancel sign-in'),
                            ),
                          TextButton(
                            onPressed: loading || widget.connecting || _resetting
                                ? null
                                : () async {
                                    final address = email.text.trim();
                                    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
                                        .hasMatch(address)) {
                                      setState(() => emailError =
                                          'Enter your admin email first.');
                                      return;
                                    }
                                    // A2-32: one reset request at a time.
                                    setState(() => _resetting = true);
                                    try {
                                      await AdminIdentity.resetPassword(
                                              address)
                                          .timeout(
                                              const Duration(seconds: 15));
                                      if (mounted) {
                                        setState(() => signInError =
                                            'Password reset email sent. Check your inbox.');
                                      }
                                    } catch (error, stack) {
                                      logCaughtError('login page', error, stack);
                                      if (mounted) {
                                        setState(() => signInError =
                                            'Could not send reset email. Try again later.');
                                      }
                                    } finally {
                                      if (mounted) {
                                        setState(() => _resetting = false);
                                      }
                                    }
                                  },
                            child: const Text('Forgot password?'),
                          ),
                          const SizedBox(height: 14),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                Icons.verified_user_outlined,
                                size: 16,
                                color: colors.onSurfaceVariant,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                'Admin access only',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ],
                      )),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      )),
    );
  }
}
