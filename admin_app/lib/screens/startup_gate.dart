import 'dart:async';
import '../services/error_logging.dart';

import 'package:flutter/material.dart';
import 'login_page.dart';

/// Show a visible, retryable startup state before the authenticated Admin UI.
class StartupGate extends StatefulWidget {
  const StartupGate({super.key, required this.initialize, required this.child});

  final Future<void> Function() initialize;
  final Widget child;

  @override
  State<StartupGate> createState() => _StartupGateState();
}

class _StartupGateState extends State<StartupGate> {
  static const _startupTimeout = Duration(seconds: 30);

  Future<void>? _initialization;
  bool _initializationFailed = false;
  bool _timedOut = false;
  late Future<void> _ready;

  Future<void> _initializeOnce() async {
    try {
      await widget.initialize();
    } catch (error, stack) {
      logCaughtError('startup gate', error, stack);
      _initializationFailed = true;
      rethrow;
    }
  }

  Future<void> _start() {
    final operation = _initialization ??= _initializeOnce();
    // Timeout only changes the message; a late success still recovers
    // automatically without a manual Retry tap (A-37). Retry is offered
    // meanwhile and keeps waiting on the same operation (no overlap).
    return operation.timeout(_startupTimeout, onTimeout: () {
      if (mounted) setState(() => _timedOut = true);
      return operation;
    });
  }

  void _retry() {
    // A timeout does not cancel the underlying backend/session restoration.
    // Keep waiting for that same operation instead of starting a second
    // Supabase initialization. Only a completed failure may start over.
    if (_initializationFailed) {
      _initialization = null;
      _initializationFailed = false;
    }
    setState(() {
      _timedOut = false;
      _ready = _start();
    });
  }

  @override
  void initState() {
    super.initState();
    _ready = _start();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
        future: _ready,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.done &&
              !snapshot.hasError) {
            return widget.child;
          }
          // Show the login screen before Dashboard data or Auth checks start.
          // The form is non-interactive until Supabase restores its session.
          // AuthGate still strictly verifies Admin role before mounting UI.
          if (snapshot.connectionState != ConnectionState.done &&
              !_timedOut) {
            return const LoginPage(connecting: true);
          }
          return Scaffold(
              body: Center(
                  child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text('NCA Admin',
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 20),
              const Text(
                  'Could not connect. Check your connection and retry.'),
              const SizedBox(height: 16),
              FilledButton(onPressed: _retry, child: const Text('Retry')),
            ]),
          )));
        },
      );
}
