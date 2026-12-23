import 'package:flutter/material.dart';
import '../services/error_logging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../services/function_gateway.dart';
import '../widgets/unsaved_changes_guard.dart';
import '../widgets/admin_feedback.dart';
import '../services/myanmar_time.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Audience count from the preview response. The gateway may deliver
/// the count as int, double or string depending on route; accept all
/// (an int-only check previously showed a false "could not verify").
int? parseAudienceCount(Object? value) {
  final parsed = switch (value) {
    int v => v,
    num v => v.toInt(),
    String v => int.tryParse(v.trim()),
    _ => null,
  };
  return parsed != null && parsed >= 0 ? parsed : null;
}

class ViewerNotificationsPage extends StatefulWidget {
  const ViewerNotificationsPage({
    super.key,
    this.initialTitle = '',
    this.initialBody = '',
  });

  final String initialTitle;
  final String initialBody;

  @override
  State<ViewerNotificationsPage> createState() =>
      _ViewerNotificationsPageState();
}

class _ViewerNotificationsPageState extends State<ViewerNotificationsPage> {
  late final _title = TextEditingController(text: widget.initialTitle);
  late final _body = TextEditingController(text: widget.initialBody);
  final _image = TextEditingController();
  final _testCode = TextEditingController();
  late Future<dynamic> _report = _load();
  final _requests = <(String, String, String, String), String>{};
  final _form = GlobalKey<FormState>();
  final _titleFocus = FocusNode();
  final _bodyFocus = FocusNode();
  final _imageFocus = FocusNode();
  final _testCodeFocus = FocusNode();
  bool _requireTestCode = false;
  final _exit = FormExitHandle();
  String _destination = 'home';
  bool _busy = false;
  dynamic _lastReport;
  bool _previewing = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      final saved = prefs.getString('nca_admin_test_device_code');
      if (mounted && saved != null && _testCode.text.isEmpty) {
        setState(() => _testCode.text = saved);
        _exit.resetBaseline(); // A2-38: async population is not an edit
      }
    }).catchError((Object e, StackTrace s) { logCaughtError('test code load', e, s); });
    _testCode.addListener(() {
      final code = _testCode.text.trim();
      if (RegExp(r'^[0-9a-f-]{36}$', caseSensitive: false).hasMatch(code)) {
        SharedPreferences.getInstance()
            .then((p) => p.setString('nca_admin_test_device_code', code))
            .catchError((Object e, StackTrace s) { logCaughtError('test code save', e, s); return false; });
      }
    });
  }

  Future<dynamic> _load() => Supabase.instance.client
      .rpc('viewer_notification_report')
      .timeout(const Duration(seconds: 12));

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _image.dispose();
    _testCode.dispose();
    _titleFocus.dispose();
    _bodyFocus.dispose();
    _imageFocus.dispose();
    _testCodeFocus.dispose();
    super.dispose();
  }

  Future<Map> _invoke(Map<String, dynamic> body) async {
    // Through the gateway: VPN-aware routing, single attempt for sends.
    final data = await FunctionGateway.invoke('viewer-notify', body: body)
        .timeout(const Duration(seconds: 35));
    if (data is! Map) {
      throw StateError('Notification service returned an invalid response.');
    }
    return data;
  }

  Future<void> _run(Future<String> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final message = await work();
      if (mounted) setState(() => _status = message);
    } catch (error) {
      final details = error is FunctionException ? error.details : null;
      if (mounted) {
        setState(
          () => _status = details is Map && details['error'] is String
              ? details['error'] as String
              : 'Could not confirm the request. Check the report.',
        );
      }
    } finally {
      if (mounted)
        setState(() {
          _busy = false;
          _report = _load();
        });
    }
  }

  String? _validateImage(String? value) {
    final imageUrl = (value ?? '').trim();
    if (imageUrl.isEmpty) return null;
    final uri = Uri.tryParse(imageUrl);
    return uri == null ||
            uri.scheme != 'https' ||
            uri.host.isEmpty ||
            uri.userInfo.isNotEmpty ||
            imageUrl.contains(RegExp(r'\s'))
        ? 'Enter a direct HTTPS image URL.'
        : null;
  }

  /// Per-field validation with focus on the first error (Admin-9).
  bool _validate({required bool testSend}) {
    _requireTestCode = testSend;
    if (_form.currentState?.validate() == true) return true;
    final focus = _title.text.trim().isEmpty
        ? _titleFocus
        : _body.text.trim().isEmpty
            ? _bodyFocus
            : _validateImage(_image.text) != null
                ? _imageFocus
                : _testCodeFocus;
    focus.requestFocus();
    return false;
  }

  Future<void> _confirm() async {
    if (_busy || _previewing) return;
    if (!_validate(testSend: false)) return;
    final title = _title.text.trim();
    final body = _body.text.trim();
    final destination = _destination;
    final imageUrl = _image.text.trim();

    setState(() => _previewing = true);
    final int? count;
    try {
      final preview = await _invoke({'action': 'preview_audience'});
      count = parseAudienceCount(preview['count']);
    } catch (error, stack) {
      logCaughtError('viewer notifications page', error, stack);
      if (mounted) {
        setState(() {
          _previewing = false;
          _status = 'Could not verify how many devices will receive this. Try again.';
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() => _previewing = false);
    if (count == null || count < 1) {
      setState(() => _status = 'No viewer devices are opted in yet.');
      return;
    }

    // Large sends need a typed confirmation (Admin-1).
    final typed = TextEditingController();
    final needsTyped = count >= 50;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Send to about $count ${count == 1 ? 'device' : 'devices'}.'),
              Text(destination == 'live2' ? 'Opens the Live 2 match list.' : 'Opens the Viewer home screen.'),
              const Text('A sent announcement cannot be recalled.'),
              const SizedBox(height: 12),
              Text(body),
              if (imageUrl.isNotEmpty) ...[
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 130,
                  child: Image.network(
                    imageUrl,
                    cacheWidth: 720,
                    fit: BoxFit.contain,
                    semanticLabel: 'Notification image',
                    errorBuilder: (_, __, ___) => const Center(child: Text('Image preview unavailable.')),
                  ),
                ),
              ],
              if (needsTyped) ...[
                const SizedBox(height: 16),
                Text('This reaches $count devices. Type SEND to confirm.'),
                const SizedBox(height: 8),
                TextField(
                  controller: typed,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: 'Type SEND *'),
                  onChanged: (_) => setDialogState(() {}),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: needsTyped && typed.text.trim() != 'SEND'
                ? null
                : () => Navigator.pop(context, true),
            child: const Text('Send to viewers'),
          ),
        ],
        ),
      ),
    );
    typed.dispose();
    if (accepted != true || !mounted) return;
    final key = (title, body, destination, imageUrl);
    await _run(() async {
      final response = await _invoke({
        'id': _requests.putIfAbsent(key, () => const Uuid().v4()),
        'title': title,
        'body': body,
        'destination': destination,
        if (imageUrl.isNotEmpty) 'imageUrl': imageUrl,
      });
      if (response['state'] != 'accepted')
        return 'The request is recorded. Check the report.';
      _requests.remove(key);
      // A2-15: clear the form so the same announcement cannot be
      // re-sent with one accidental tap.
      _title.clear();
      _body.clear();
      _image.clear();
      _destination = 'home';
      _exit.resetBaseline();
      return 'Firebase accepted the notification. Form cleared.';
    });
  }

  /// Test-send to one viewer device using the existing backend
  /// `testInstallation` support (Admin-1). No broadcast is sent.
  Future<void> _sendTest() async {
    if (_busy || _previewing) return;
    final title = _title.text.trim();
    final body = _body.text.trim();
    final imageUrl = _image.text.trim();
    final code = _testCode.text.trim();
    if (!_validate(testSend: true)) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Send test to my device?'),
        content: Text(
          'Only the test device receives “$title”. '
          'No other viewer is notified.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('Send test'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    final destination = _destination;
    final key = (title, body, destination, 'test:$code:$imageUrl');
    await _run(() async {
      final response = await _invoke({
        'id': _requests.putIfAbsent(key, () => const Uuid().v4()),
        'title': title,
        'body': body,
        'destination': destination,
        'testInstallation': code,
        if (imageUrl.isNotEmpty) 'imageUrl': imageUrl,
      });
      if (response['state'] != 'accepted')
        return 'The test request is recorded. Check the report.';
      _requests.remove(key);
      return 'Test sent. Check the test device.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final blocked = _busy || _previewing;
    return UnsavedChangesGuard(
      handle: _exit,
      controllers: [_title, _body, _image, _testCode],
      dirty: () => _destination != 'home',
      busy: blocked,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Viewer Notifications'),
          actions: [
            IconButton(
              tooltip: 'Refresh report',
              onPressed:
                  blocked ? null : () => setState(() => _report = _load()),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: AdminMaxWidth(child: Form(key: _form, child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _title,
              focusNode: _titleFocus,
              enabled: !blocked,
              maxLength: 80,
              validator: (value) => (value ?? '').trim().isEmpty
                  ? 'Enter a notification title.'
                  : null,
              decoration: const InputDecoration(labelText: 'Title *'),
            ),
            TextFormField(
              controller: _body,
              focusNode: _bodyFocus,
              enabled: !blocked,
              maxLength: 240,
              maxLines: 3,
              validator: (value) => (value ?? '').trim().isEmpty
                  ? 'Enter the notification message.'
                  : null,
              decoration: const InputDecoration(labelText: 'Message *'),
            ),
            TextFormField(
              controller: _image,
              focusNode: _imageFocus,
              enabled: !blocked,
              maxLength: 1024,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              validator: _validateImage,
              decoration: const InputDecoration(
                labelText: 'Image URL (optional)',
              ),
            ),
            AdminLogoPreview(controller: _image, label: 'Notification image preview'),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _destination,
              decoration: const InputDecoration(labelText: 'Open in Viewer'),
              items: const [
                DropdownMenuItem(value: 'home', child: Text('Home')),
                DropdownMenuItem(value: 'live2', child: Text('Live 2 match list')),
              ],
              onChanged: blocked
                  ? null
                  : (value) => setState(() => _destination = value ?? 'home'),
            ),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              leading: const Icon(Icons.phone_android_outlined),
              title: const Text('Send a test first'),
              subtitle: const Text('Send only to your own Viewer device before broadcasting.'),
              children: [
                TextFormField(
                  controller: _testCode,
                  focusNode: _testCodeFocus,
                  enabled: !blocked,
                  autocorrect: false,
                  enableSuggestions: false,
                  validator: (value) {
                    if (!_requireTestCode) return null;
                    final code = (value ?? '').trim();
                    return RegExp(
                      r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
                      caseSensitive: false,
                    ).hasMatch(code)
                        ? null
                        : 'Paste the test device code (a UUID) from the Viewer device.';
                  },
                  decoration: const InputDecoration(
                    labelText: 'Test device code *',
                    helperText: 'Paste once — saved on this Admin device. On your Viewer device open Settings and long-press "What\'s new" to copy its test code (announcements must be enabled there).',
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: blocked ? null : _sendTest,
                    icon: const Icon(Icons.send_outlined),
                    label: const Text('Send test to my device'),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: blocked ? null : _confirm,
              icon: blocked
                  ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.preview_outlined),
              label: Text(_previewing ? 'Checking audience…' : _busy ? 'Working…' : 'Preview announcement'),
            ),
            if (_status case final message?) Semantics(
              liveRegion: true,
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.info_outline),
                title: Text(message),
              ),
            ),
            const Divider(),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              leading: const Icon(Icons.history_rounded),
              title: const Text('Notification history'),
              children: [
                TextButton.icon(
                  onPressed: blocked
                      ? null
                      : () => _run(() async {
                            await _invoke({'action': 'refresh_delivery'});
                            return 'Delivery report updated.';
                          }),
                  icon: const Icon(Icons.sync),
                  label: const Text('Refresh delivered counts'),
                ),
                FutureBuilder<dynamic>(
                  future: _report,
                  initialData: _lastReport,
                  builder: (context, snapshot) {
                    if (snapshot.hasData && snapshot.data is Map) {
                      _lastReport = snapshot.data;
                    }
                    if (snapshot.connectionState != ConnectionState.done &&
                        snapshot.data is! Map)
                      return const LinearProgressIndicator();
                    if (snapshot.data is! Map)
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.cloud_off_outlined,
                            color: Theme.of(context).colorScheme.error),
                        title: const Text('Delivery report unavailable.'),
                        trailing: TextButton.icon(
                          onPressed: () =>
                              setState(() => _report = _load()),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry'),
                        ),
                      );
                    final data = snapshot.data;
                    final campaigns = (data['campaigns'] as List? ?? const [])
                        .whereType<Map>()
                        .take(50);
                    if (campaigns.isEmpty) {
                      return const Text('No notifications sent yet.');
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final row in campaigns)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(
                              (row['test'] == true ? 'Test · ' : '') +
                                  row['title'].toString(),
                            ),
                            subtitle: Text(
                              'Targeted ' +
                                  row['targeted'].toString() +
                                  ' · Delivered ' +
                                  (row['delivered'] ?? 'Pending').toString() +
                                  ' · Opened ' +
                                  row['opened'].toString() +
                                  ' · ' +
                                  row['state'].toString() +
                                  (DateTime.tryParse('${row['created_at']}') == null
                                      ? ''
                                      : ' · ${myanmarLabel(DateTime.parse('${row['created_at']}'))}'),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ],
        ))),
      ),
    );
  }
}
