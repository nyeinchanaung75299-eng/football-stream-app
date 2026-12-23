import 'dart:async';
import 'error_logging.dart';
import 'image_host_guard.dart';
import 'viewer_helpers.dart';
import 'viewer_preferences.dart';
import 'dart:convert' show utf8;
import 'dart:typed_data' show BytesBuilder;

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
import 'package:crypto/crypto.dart' show sha256;

class ViewerNotifications {
  static final instance = ViewerNotifications._();
  ViewerNotifications._();

  static const _topic = 'nca_viewers';
  static const _system = MethodChannel('football_stream/viewer_notifications');
  static const _imageLimit = 1024 * 1024;
  final destination = ValueNotifier<String?>(null);
  // V38: the Device-code Settings section was removed (user-dislikes 12);
  // the dead installationCode notifier is gone. The installation id/secret
  // stay in app-private SharedPreferences (no secure-storage dependency;
  // adding one is an owner/size decision, V41).
  /// True when a pre-permission rationale should be shown (Viewer-34).
  final rationalePending = ValueNotifier<bool>(false);

  Future<void> requestPermissionFromRationale() async {
    rationalePending.value = false;
    try {
      await _preferences.setBool('nca_push_permission_requested', true);
      await FirebaseMessaging.instance.requestPermission();
      await _syncRegistration();
    } catch (error) {
      debugPrint('[notifications] permission request failed (${error.runtimeType})');
    }
  }

  Future<void> dismissRationale() async {
    rationalePending.value = false;
    try {
      await _preferences.setBool('nca_push_permission_requested', true);
    } catch (error) {
      debugPrint('[notifications] rationale dismiss persist failed (${error.runtimeType})');
    }
  }

  /// Recovery path after denial: Android notification settings.
  Future<void> openNotificationSettings() async {
    try {
      await _system.invokeMethod<void>('openNotificationSettings');
    } catch (error) {
      debugPrint('[notifications] open settings failed (${error.runtimeType})');
    }
  }
  late SharedPreferences _preferences;
  late Future<void> _backend;
  String? _installationId;
  String? _installationSecret;
  String? _registeredToken;
  Future<void>? _identityRegistration;
  DateTime? _lastRegistrationAttempt;
  Future<String?>? _appVersion;
  bool _initialized = false;
  bool _crashReportingInstalled = false;
  bool _configured = false;
  bool _registrationPending = false;
  bool _recordingActivity = false;
  Future<void>? _registration;

  Future<void>? _initializeFuture;

  Future<void> initialize(Future<void> backendReady) {
    // V15: idempotent. Re-entry must not add duplicate FCM listeners,
    // method handlers, or crash handlers, or reassign late fields. A
    // failed attempt clears the future so a later call can retry.
    return _initializeFuture ??= _initialize(backendReady).catchError(
      (Object error, StackTrace stack) {
        _initializeFuture = null;
        _initialized = false;
        Error.throwWithStackTrace(error, stack);
      },
    );
  }

  Future<void> _initialize(Future<void> backendReady) async {
    _initialized = true;
    _backend = backendReady;
    _preferences = await SharedPreferences.getInstance();
    _appVersion ??= PackageInfo.fromPlatform()
        .then<String?>((info) {
          final version = info.version.trim();
          return version.isEmpty ? null : version;
        })
        .catchError((Object e, StackTrace s) { logCaughtError('app version', e, s); return null; });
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
      // V15: provisional authorization can still deliver quietly; do not
      // treat it as denied (which used to unsubscribe the device).
      if (settings.authorizationStatus != AuthorizationStatus.authorized &&
          settings.authorizationStatus != AuthorizationStatus.provisional) {
        rationalePending.value = true;
      } else {
        await _preferences.setBool('nca_push_permission_requested', true);
      }
    }
    await _syncRegistration();
  }

  Future<void> onResume() async {
    if (!_initialized) return;
    await Future.wait([recordActivity(), _syncRegistration()]);
  }

  Future<void> _consumeLocalTap() async {
    final data = await _system.invokeMapMethod<String, dynamic>('consumeTap');
    if (data != null) _open(data);
  }

  final Set<String> _shownForegroundIds = {};

  Future<void> _show(RemoteMessage message) async {
    final notification = message.notification;
    if (notification == null) return;
    // V2-30: foreground dedupe by campaign/message id.
    final dedupeId =
        message.data['campaign_id']?.toString() ?? message.messageId;
    if (dedupeId != null && !_shownForegroundIds.add(dedupeId)) return;
    if (_shownForegroundIds.length > 50) {
      _shownForegroundIds.remove(_shownForegroundIds.first);
    }
    // F4#73 quiet hours: suppress foreground alerts at night. (System
    // tray delivery while the app is killed is OS/FCM-controlled.)
    final prefs = ViewerPreferences.instance;
    await prefs.load();
    if (prefs.quietHours &&
        inQuietHours(DateTime.now(), prefs.quietStartHour, prefs.quietEndHour)) {
      return;
    }
    final id = message.data['campaign_id']?.toString() ?? message.messageId;
    try {
      final image = await _loadImage(
        notification.android?.imageUrl ?? message.data['image_url']?.toString(),
      );
      // V2-30: recheck quiet hours after the image load.
      if (prefs.quietHours &&
          inQuietHours(DateTime.now(), prefs.quietStartHour, prefs.quietEndHour)) {
        return;
      }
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
        uri.userInfo.isNotEmpty ||
        _isPrivateHost(uri.host)) {
      return null;
    }
    // V-21: a public hostname must not resolve to a private address.
    if (await imageHostResolvesToPrivate(uri.host)) return null;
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
    } catch (error, stack) {
      logCaughtError('viewer_notifications', error, stack);
      return null;
    } finally {
      client.close();
    }
  }

  /// V43/V-21: notification images come from the campaign payload; never
  /// fetch loopback/private-network hosts from it, literally or via DNS
  /// rebinding (image_host_guard). A full host allowlist still needs the
  /// operator's image host list, which is not in the repo.
  static bool _isPrivateHost(String host) {
    var h = host.toLowerCase().trim();
    if (h.startsWith('[') && h.endsWith(']')) h = h.substring(1, h.length - 1);
    if (h.endsWith('.')) h = h.substring(0, h.length - 1); // trailing dot
    if (h == 'localhost' ||
        h.endsWith('.local') ||
        h.endsWith('.internal') ||
        h.endsWith('.home.arpa')) {
      return true;
    }
    // Integer / hex / octal IPv4 forms (2130706433, 0x7f000001, 0177.0.0.1).
    int? parsePart(String p) {
      if (p.startsWith('0x')) return int.tryParse(p.substring(2), radix: 16);
      if (p.length > 1 && p.startsWith('0')) {
        return int.tryParse(p, radix: 8);
      }
      return int.tryParse(p);
    }
    bool privateV4(int a, int b) =>
        a == 10 ||
        a == 127 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        (a == 169 && b == 254) ||
        (a == 100 && b >= 64 && b <= 127) ||
        (a == 192 && b == 0) ||
        (a == 198 && (b == 18 || b == 19)) ||
        a == 0 ||
        a >= 240;
    final single = parsePart(h);
    if (single != null && !h.contains('.') && !h.contains(':')) {
      return privateV4((single >> 24) & 0xff, (single >> 16) & 0xff);
    }
    final parts = h.split('.').map(parsePart).toList();
    if (parts.length == 4 && parts.every((part) => part != null)) {
      return privateV4(parts[0]!, parts[1]!);
    }
    if (h.contains(':')) {
      // IPv6: loopback, unspecified, link-local fe80::/10,
      // unique-local fc00::/7 (incl. fd00::/8), v4-mapped private.
      if (h == '::1' || h == '::') return true;
      final first = int.tryParse(h.split(':').first, radix: 16) ?? 0;
      if ((first & 0xffc0) == 0xfe80) return true;
      if ((first & 0xfe00) == 0xfc00) return true;
      if (h.startsWith('::ffff:')) {
        final tail = h.substring(7).split('.').map(parsePart).toList();
        if (tail.length == 4 && tail.every((p) => p != null)) {
          return privateV4(tail[0]!, tail[1]!);
        }
        return true;
      }
      return false;
    }
    return false;
  }

  void _enableCrashReporting() {
    if (_crashReportingInstalled) return;
    _crashReportingInstalled = true;
    final previousFlutterError = FlutterError.onError;
    final previousPlatformError = PlatformDispatcher.instance.onError;
    FlutterError.onError = (details) {
      previousFlutterError?.call(details);
      // V17: caught errors routed through logCaughtError (library 'nca')
      // are non-fatal with a stable context; only uncaught framework
      // errors are fatal, so crash-free metrics stay meaningful.
      if (details.library == 'nca') {
        unawaited(FirebaseCrashlytics.instance.recordError(
          details.exception,
          details.stack,
          fatal: false,
          reason: details.context?.toString() ?? 'caught',
        ));
      } else {
        unawaited(
            FirebaseCrashlytics.instance.recordFlutterFatalError(details));
      }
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
    if (!_initialized || _recordingActivity || _installationId == null) return;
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
        // V3-38: at most one activity write per Myanmar day (unless the
        // app version changed, handled by the version check above).
        const myanmarOffset = Duration(hours: 6, minutes: 30);
        final current = now.add(myanmarOffset);
        final last = lastRecorded.add(myanmarOffset);
        if (!now.difference(lastRecorded).isNegative &&
            last.year == current.year &&
            last.month == current.month &&
            last.day == current.day) {
          return;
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
    } catch (error, stack) {
      logCaughtError('viewer_notifications', error, stack);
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
            settings.authorizationStatus == AuthorizationStatus.authorized ||
            settings.authorizationStatus == AuthorizationStatus.provisional;
        final previouslyRegistered =
            _preferences.getBool('nca_push_enabled') ?? false;
        if (!allowed) {
          if (!previouslyRegistered && _registeredToken == null) continue;
          await messaging.unsubscribeFromTopic(_topic);
          await _recordToken(null);
          _registeredToken = null;
          await _preferences.remove('nca_push_token_hash');
          await _preferences.setBool('nca_push_enabled', false);
          await messaging.setDeliveryMetricsExportToBigQuery(false);
          continue;
        }
        final token = await messaging.getToken();
        if (token == null || token == _registeredToken) continue;
        // V15: persist a token hash + app version so a restart with an
        // unchanged token does not re-subscribe and re-write to Supabase.
        final tokenHash = sha256.convert(utf8.encode(token)).toString();
        final version = await _appVersion;
        if (previouslyRegistered &&
            _preferences.getString('nca_push_token_hash') == tokenHash &&
            _preferences.getString('nca_push_token_version') == version) {
          _registeredToken = token;
          continue;
        }
        await messaging.subscribeToTopic(_topic);
        await _preferences.setBool('nca_push_enabled', true);
        await _recordToken(token);
        _registeredToken = token;
        await _preferences.setString('nca_push_token_hash', tokenHash);
        if (version != null) {
          await _preferences.setString('nca_push_token_version', version);
        }
        await messaging.setDeliveryMetricsExportToBigQuery(true);
      } catch (error, stack) {
      logCaughtError('viewer_notifications', error, stack);
        // Recheck permission and registration again the next time Viewer opens.
      }
    }
  }

  void _open(Map<String, dynamic> data) {
    final target = data['destination'];
    // V43: channels/highlights destinations are honoured too, not only
    // home/live2; unknown values still default to Live in the tab page.
    if (target == 'home' ||
        target == 'live2' ||
        target == 'channels' ||
        target == 'highlights' ||
        target == 'hl') {
      destination.value = target as String;
    }
    final id = data['campaign_id'];
    if (id is String && id.isNotEmpty && _installationId != null) {
      unawaited(_noteOpenedOnce(id));
    }
  }

  /// V43: count a campaign open once per device, however often the same
  /// notification is tapped. Bounded local list (newest 20).
  Future<void> _noteOpenedOnce(String id) async {
    if (!_initialized) return;
    final seen =
        _preferences.getStringList('nca_campaign_opened_v1') ?? <String>[];
    if (seen.contains(id)) return;
    // V3-38: mark seen only after the RPC succeeds, so a failed count
    // can be retried on the next tap.
    if (!await _noteOpened(id)) return;
    seen.add(id);
    while (seen.length > 20) {
      seen.removeAt(0);
    }
    await _preferences.setStringList('nca_campaign_opened_v1', seen);
  }

  Future<bool> _noteOpened(String id) async {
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
      return true;
    } catch (error, stack) {
      logCaughtError('viewer_notifications', error, stack);
      return false;
    }
  }
}
