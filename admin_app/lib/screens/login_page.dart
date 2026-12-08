import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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

  @override
  void dispose() {
    email.dispose();
    password.clear();
    password.dispose();
    super.dispose();
  }

  Future<void> login() async {
    if (loading || widget.connecting) return;
    if (email.text.trim().isEmpty || password.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter your admin email and password.')),
      );
      return;
    }

    setState(() {
      loading = true;
      signInError = null;
    });
    final watch = Stopwatch()..start();
    final route = Uri.tryParse(selectedBackend ?? '')?.host;
    unawaited(AnalyticsService.capture('admin login attempted'));
    try {
      await Supabase.instance.client.auth
          .signInWithPassword(email: email.text.trim(), password: password.text)
          // Allow the Auth relay to finish waiting on Supabase.
          .timeout(const Duration(seconds: 45));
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
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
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
                      child: Column(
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
                            decoration: const InputDecoration(
                              labelText: 'Admin email',
                              prefixIcon: Icon(Icons.alternate_email_rounded),
                            ),
                          ),
                          const SizedBox(height: 14),
                          TextField(
                            controller: password,
                            enabled: !widget.connecting && !loading,
                            obscureText: hidePassword,
                            onSubmitted: (_) => loading ? null : login(),
                            decoration: InputDecoration(
                              labelText: 'Password',
                              prefixIcon: const Icon(
                                Icons.lock_outline_rounded,
                              ),
                              suffixIcon: IconButton(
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
                                    ? 'CONNECTING...'
                                    : loading
                                    ? 'SIGNING IN...'
                                    : signInError == null
                                    ? 'SIGN IN'
                                    : 'TRY AGAIN',
                              ),
                            ),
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
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
