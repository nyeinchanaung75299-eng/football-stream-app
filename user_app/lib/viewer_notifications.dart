import 'dart:async';
import 'dart:ui';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

class ViewerNotifications {
  static final instance = ViewerNotifications._();
  ViewerNotifications._();

  static const _topic = 'nca_viewers';
  final destination = ValueNotifier<String?>(null);
  final _foreground = StreamController<RemoteMessage>.broadcast();
  Stream<RemoteMessage> get foreground => _foreground.stream;
  late SharedPreferences _preferences;
  late Future<void> _backend;
  String? installationId;
  bool configured = false;
  bool enabled = false;
  bool _recordingActivity = false;

  Future<void> initialize(Future<void> backendReady) async {
    _backend = backendReady;
    _preferences = await SharedPreferences.getInstance();
    installationId =
        _preferences.getString('nca_install_id') ?? const Uuid().v4();
    await _preferences.setString('nca_install_id', installationId!);
    enabled = _preferences.getBool('nca_push_enabled') ?? false;
    unawaited(recordActivity());
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;

    await Firebase.initializeApp();
    _enableCrashReporting();
    configured = true;
    FirebaseMessaging.onMessage.listen(_foreground.add);
    FirebaseMessaging.onMessageOpenedApp.listen(open);
    final messaging = FirebaseMessaging.instance;
    messaging.onTokenRefresh.listen((token) async {
      if (!enabled) return;
      try {
        await messaging.subscribeToTopic(_topic);
        await _recordToken(token);
      } catch (_) {}
    });

    final initial = await messaging.getInitialMessage();
    if (initial != null) open(initial);
    if (!enabled) return;
    if ((await messaging.getNotificationSettings()).authorizationStatus !=
        AuthorizationStatus.authorized) {
      await setEnabled(false);
      return;
    }
    final token = await messaging.getToken();
    if (token != null) {
      await messaging.subscribeToTopic(_topic);
      await _recordToken(token);
    }
  }

  void _enableCrashReporting() {
    final previousFlutterError = FlutterError.onError;
    final previousPlatformError = PlatformDispatcher.instance.onError;
    FlutterError.onError = (details) {
      previousFlutterError?.call(details);
      unawaited(FirebaseCrashlytics.instance.recordFlutterFatalError(details));
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      unawaited(
        FirebaseCrashlytics.instance.recordError(error, stack, fatal: true),
      );
      return previousPlatformError?.call(error, stack) ?? true;
    };
  }

  Future<void> recordActivity() async {
    if (_recordingActivity || installationId == null) return;
    final now = DateTime.now().toUtc();
    final lastRecordedMs = _preferences.getInt('nca_activity_recency_ms');
    if (lastRecordedMs != null) {
      final lastRecorded = DateTime.fromMillisecondsSinceEpoch(
        lastRecordedMs,
        isUtc: true,
      );
      final elapsed = now.difference(lastRecorded);
      if (!elapsed.isNegative && elapsed < const Duration(minutes: 15)) {
        const myanmarOffset = Duration(hours: 6, minutes: 30);
        final currentMyanmarDay = now.add(myanmarOffset).day;
        if (lastRecorded.add(myanmarOffset).day == currentMyanmarDay) return;
      }
    }
    _recordingActivity = true;
    try {
      await _backend;
      await Supabase.instance.client
          .rpc(
            'note_viewer_installation',
            params: {'p_installation_id': installationId},
          )
          .timeout(const Duration(seconds: 8));
      await _preferences.setInt(
        'nca_activity_recency_ms',
        now.millisecondsSinceEpoch,
      );
    } catch (_) {
      // An analytics failure must never delay the Viewer.
    } finally {
      _recordingActivity = false;
    }
  }

  Future<void> _recordToken(String? token) async {
    await _backend;
    await Supabase.instance.client
        .rpc(
          'note_viewer_installation',
          params: {
            'p_installation_id': installationId,
            'p_token': token,
            'p_update_token': true,
          },
        )
        .timeout(const Duration(seconds: 8));
  }

  Future<void> setEnabled(bool value) async {
    if (!configured) throw StateError('Push notifications are unavailable.');
    final messaging = FirebaseMessaging.instance;
    if (!value) {
      await messaging.unsubscribeFromTopic(_topic);
      enabled = false;
      await _preferences.setBool('nca_push_enabled', false);
      await messaging.setDeliveryMetricsExportToBigQuery(false);
      await _recordToken(null);
      return;
    }
    final settings = await messaging.requestPermission();
    if (settings.authorizationStatus != AuthorizationStatus.authorized) {
      throw StateError('Allow notifications in Android settings.');
    }
    final token = await messaging.getToken();
    if (token == null) throw StateError('Could not register this device.');
    await messaging.subscribeToTopic(_topic);
    try {
      await _recordToken(token);
    } catch (_) {
      await messaging.unsubscribeFromTopic(_topic);
      rethrow;
    }
    enabled = true;
    await _preferences.setBool('nca_push_enabled', true);
    await messaging.setDeliveryMetricsExportToBigQuery(true);
  }

  void open(RemoteMessage message) {
    final target = message.data['destination'];
    if (target == 'home' || target == 'live2') destination.value = target;
    final id = message.data['campaign_id'];
    if (id is String && installationId != null) unawaited(_noteOpened(id));
  }

  Future<void> _noteOpened(String id) async {
    try {
      await _backend;
      await Supabase.instance.client
          .rpc(
            'note_viewer_notification_open',
            params: {'p_campaign_id': id, 'p_installation_id': installationId},
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }
}
