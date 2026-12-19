import 'dart:async';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

class ViewerNotifications {
  static final instance = ViewerNotifications._();
  ViewerNotifications._();

  static const _topic = 'nca_viewers';
  static const _system = MethodChannel('football_stream/viewer_notifications');
  static const _imageLimit = 1024 * 1024;
  final destination = ValueNotifier<String?>(null);
  /// Admin-1: the installation code shown in Settings (copyable) so
  /// the operator can send a test notification to this device. This
  /// is the installation id only; the Backend-2 secret is never
  /// displayed or shared.
  final installationCode = ValueNotifier<String?>(null);
  /// True when a pre-permission rationale should be shown (Viewer-34).
  final rationalePending = ValueNotifier<bool>(false);

  Future<void> requestPermissionFromRationale() async {
    rationalePending.value = false;
    try {
      await _preferences.setBool('nca_push_permission_requested', true);
      await FirebaseMessaging.instance.requestPermission();
      await _syncRegistration();
    } catch (_) {}
  }

  Future<void> dismissRationale() async {
    rationalePending.value = false;
    try {
      await _preferences.setBool('nca_push_permission_requested', true);
    } catch (_) {}
  }

  /// Recovery path after denial: Android notification settings.
  Future<void> openNotificationSettings() async {
    try {
      await _system.invokeMethod<void>('openNotificationSettings');
    } catch (_) {}
  }
  late SharedPreferences _preferences;
  late Future<void> _backend;
  String? _installationId;
  String? _installationSecret;
  String? _registeredToken;
  Future<void>? _identityRegistration;
  DateTime? _lastRegistrationAttempt;
  late final Future<String?> _appVersion;
  bool _configured = false;
  bool _registrationPending = false;
  bool _recordingActivity = false;
  Future<void>? _registration;

  Future<void> initialize(Future<void> backendReady) async {
    _backend = backendReady;
    _preferences = await SharedPreferences.getInstance();
    _appVersion = PackageInfo.fromPlatform()
        .then<String?>((info) {
          final version = info.version.trim();
          return version.isEmpty ? null : version;
        })
        .catchError((Object _) => null);
    _installationId = _preferences.getString('nca_install_id');
    _installationSecret = _preferences.getString('nca_install_secret');
    if (_installationId == null) {
      // Provisional legacy identity. Backend-2 registration (below,
      // via recordActivity) replaces it with a server-issued id +
      // secret when the backend supports it; on an old backend or
      // offline this UUID keeps working exactly as before.
      _installationId = const Uuid().v4();
      _installationSecret = null;
      await _preferences.setString('nca_install_id', _installationId!);
      await _preferences.remove('nca_install_secret');
    }
    installationCode.value = _installationId;
    unawaited(recordActivity());
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;

    await Firebase.initializeApp();
    _enableCrashReporting();
    _system.setMethodCallHandler((call) async {
      if (call.method == 'opened') await _consumeLocalTap();
    });
    await _system.invokeMethod<void>('initialize');
    _configured = true;
    FirebaseMessaging.onMessage.listen((message) => unawaited(_show(message)));
    FirebaseMessaging.onMessageOpenedApp.listen(
      (message) => _open(message.data),
    );
    final messaging = FirebaseMessaging.instance;
    messaging.onTokenRefresh.listen((_) => unawaited(_syncRegistration()));
    final initial = await messaging.getInitialMessage();
    if (initial != null) _open(initial.data);
    await _consumeLocalTap();

    // Viewer-34: never request permission cold. Flag a rationale for the
    // UI to show at a relevant moment; the system prompt only follows an
    // explicit Allow tap there (or in Settings).
    if (!_preferences.containsKey('nca_push_permission_requested')) {
      final settings = await messaging.getNotificationSettings();
      if (settings.authorizationStatus != AuthorizationStatus.authorized) {
        rationalePending.value = true;
      } else {
        await _preferences.setBool('nca_push_permission_requested', true);
      }
    }
    await _syncRegistration();
  }

  Future<void> onResume() async {
    await Future.wait([recordActivity(), _syncRegistration()]);
  }

  Future<void> _consumeLocalTap() async {
    final data = await _system.invokeMapMethod<String, dynamic>('consumeTap');
    if (data != null) _open(data);
  }

  Future<void> _show(RemoteMessage message) async {
    final notification = message.notification;
    if (notification == null) return;
    final id = message.data['campaign_id']?.toString() ?? message.messageId;
    try {
      final image = await _loadImage(
        notification.android?.imageUrl ?? message.data['image_url']?.toString(),
      );
      await _system.invokeMethod<void>('show', {
        'id': id ?? const Uuid().v4(),
        'title': notification.title ?? 'NCA',
        'body': notification.body ?? '',
        'destination': message.data['destination']?.toString(),
        'campaign_id': message.data['campaign_id']?.toString(),
        'image': image,
      });
    } on PlatformException {
      // Android controls whether the system notification can be displayed.
    }
  }

  Future<Uint8List?> _loadImage(String? url) async {
    final uri = Uri.tryParse(url ?? '');
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty)
      return null;
    final client = http.Client();
    try {
      return await (() async {
        final request = http.Request('GET', uri)..followRedirects = false;
        final response = await client.send(request);
        if (response.statusCode != 200 ||
            (response.contentLength ?? 0) > _imageLimit ||
            !(response.headers['content-type'] ?? '').startsWith('image/')) {
          return null;
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in response.stream) {
          if (bytes.length + chunk.length > _imageLimit) return null;
          bytes.add(chunk);
        }
        return bytes.takeBytes();
      })().timeout(const Duration(seconds: 4));
    } catch (_) {
      return null;
    } finally {
      client.close();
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

  /// Backend-2: adopt a server-issued installation id + secret.
  ///
  /// `register_viewer_installation` creates a new installation and
  /// returns its one-time secret (only a hash is stored server-side);
  /// token changes for that installation then require the secret.
  /// Existing installs without a secret register once and switch id
  /// (the FCM token is re-recorded under the new id, which clears it
  /// from the legacy row). On an old backend the RPC does not exist,
  /// so this quietly keeps the legacy UUID-only identity and retries
  /// on a later launch/resume, at most once every five minutes.
  Future<void> _ensureRegisteredIdentity() async {
    if (_installationId == null || _installationSecret != null) return;
    final pending = _identityRegistration;
    if (pending != null) return pending;
    final lastAttempt = _lastRegistrationAttempt;
    if (lastAttempt != null &&
        DateTime.now().difference(lastAttempt) <
            const Duration(minutes: 5)) {
      return;
    }
    _lastRegistrationAttempt = DateTime.now();
    final registration = _registerIdentity();
    _identityRegistration = registration;
    try {
      await registration;
    } finally {
      if (identical(_identityRegistration, registration)) {
        _identityRegistration = null;
      }
    }
  }

  Future<void> _registerIdentity() async {
    try {
      await _backend;
      final result = await Supabase.instance.client
          .rpc('register_viewer_installation')
          .timeout(const Duration(seconds: 8));
      if (result is! Map) return;
      final id = result['installation_id']?.toString().trim() ?? '';
      final secret = result['secret']?.toString().trim() ?? '';
      final uuidPattern = RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
        r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      );
      if (!uuidPattern.hasMatch(id) || secret.length < 32) return;
      final previousId = _installationId;
      // Store the id first: if the app dies between the two writes,
      // the next launch simply registers again instead of holding a
      // secret that does not match the stored id. SharedPreferences
      // is app-private storage, the existing pattern for the
      // installation id; the secret is never logged or displayed.
      await _preferences.setString('nca_install_id', id);
      await _preferences.setString('nca_install_secret', secret);
      _installationId = id;
      _installationSecret = secret;
      installationCode.value = id;
      if (previousId != id) {
        // Move push registration to the new installation.
        _registeredToken = null;
        if (_configured) unawaited(_syncRegistration());
      }
    } catch (error) {
      // Old backend (RPC missing), offline or rate-limited: keep the
      // legacy identity. Registration is retried later. Not logged:
      // a partial response could contain the issued secret.
      if (error is PostgrestException &&
          (error.code == 'PGRST202' || error.code == '42883')) {
        // The RPC does not exist yet; do not retry on every resume.
        _lastRegistrationAttempt =
            DateTime.now().add(const Duration(hours: 6));
      }
    }
  }

  Map<String, dynamic> _installationParams([
    Map<String, dynamic> extra = const {},
  ]) => {
    'p_installation_id': _installationId,
    // Only send the secret once registered: old backend signatures
    // have no such parameter and PostgREST would reject the call.
    if (_installationSecret != null)
      'p_installation_secret': _installationSecret,
    ...extra,
  };

  Future<void> recordActivity() async {
    if (_recordingActivity || _installationId == null) return;
    _recordingActivity = true;
    try {
      // Before the recency throttle, so a legacy install adopts its
      // server-issued identity promptly after upgrading.
      await _ensureRegisteredIdentity();
      final version = await _appVersion;
      final now = DateTime.now().toUtc();
      final lastRecordedMs = _preferences.getInt('nca_activity_recency_ms');
      if (lastRecordedMs != null &&
          version == _preferences.getString('nca_activity_version')) {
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
      await _backend;
      final client = Supabase.instance.client;
      try {
        await client
            .rpc(
              'note_viewer_activity',
              params: _installationParams({'p_app_version': version}),
            )
            .timeout(const Duration(seconds: 8));
      } on PostgrestException catch (error) {
        if (error.code != 'PGRST202' && error.code != '42883') rethrow;
        await client
            .rpc('note_viewer_installation', params: _installationParams())
            .timeout(const Duration(seconds: 8));
        return;
      }
      if (version != null) {
        await _preferences.setString('nca_activity_version', version);
      }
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
    await _ensureRegisteredIdentity();
    await _backend;
    Future<void> record() => Supabase.instance.client
        .rpc(
          'note_viewer_installation',
          params: _installationParams({
            'p_token': token,
            'p_update_token': true,
          }),
        )
        .timeout(const Duration(seconds: 8));
    try {
      await record();
    } on PostgrestException catch (error) {
      // 42501 = the stored secret no longer matches this installation
      // (corrupt/rotated credential). Self-heal once by registering a
      // fresh installation instead of failing every token sync.
      if (error.code != '42501' || _installationSecret == null) rethrow;
      _installationSecret = null;
      _lastRegistrationAttempt = null;
      await _preferences.remove('nca_install_secret');
      await _ensureRegisteredIdentity();
      await record();
    }
  }

  Future<void> _syncRegistration() async {
    if (!_configured) return;
    _registrationPending = true;
    if (_registration != null) return;
    _registration = _processRegistration();
    try {
      await _registration;
    } finally {
      _registration = null;
    }
  }

  Future<void> _processRegistration() async {
    final messaging = FirebaseMessaging.instance;
    while (_registrationPending) {
      _registrationPending = false;
      try {
        final settings = await messaging.getNotificationSettings();
        final allowed =
            settings.authorizationStatus == AuthorizationStatus.authorized;
        final previouslyRegistered =
            _preferences.getBool('nca_push_enabled') ?? false;
        if (!allowed) {
          if (!previouslyRegistered && _registeredToken == null) continue;
          await messaging.unsubscribeFromTopic(_topic);
          await _recordToken(null);
          _registeredToken = null;
          await _preferences.setBool('nca_push_enabled', false);
          await messaging.setDeliveryMetricsExportToBigQuery(false);
          continue;
        }
        final token = await messaging.getToken();
        if (token == null || token == _registeredToken) continue;
        await messaging.subscribeToTopic(_topic);
        await _preferences.setBool('nca_push_enabled', true);
        await _recordToken(token);
        _registeredToken = token;
        await messaging.setDeliveryMetricsExportToBigQuery(true);
      } catch (_) {
        // Recheck permission and registration again the next time Viewer opens.
      }
    }
  }

  void _open(Map<String, dynamic> data) {
    final target = data['destination'];
    if (target == 'home' || target == 'live2')
      destination.value = target as String;
    final id = data['campaign_id'];
    if (id is String && _installationId != null) unawaited(_noteOpened(id));
  }

  Future<void> _noteOpened(String id) async {
    try {
      await _backend;
      await Supabase.instance.client
          .rpc(
            'note_viewer_notification_open',
            // Backend-2: registered installations must prove possession
            // of their secret to record an open; legacy installs omit it
            // (old backend signatures have no such parameter).
            params: {'p_campaign_id': id, ..._installationParams()},
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {}
  }
}
