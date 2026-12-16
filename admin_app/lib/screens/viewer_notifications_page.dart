import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../services/admin_identity.dart';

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
  final _test = TextEditingController();
  final _image = TextEditingController();
  late Future<dynamic> _report = _load();
  final _requests = <(String, String, String, String?, String), String>{};
  String _destination = 'home';
  bool _busy = false;
  String? _status;

  Future<dynamic> _load() => Supabase.instance.client
      .rpc('viewer_notification_report')
      .timeout(const Duration(seconds: 12));

  @override
  void dispose() {
    _title.dispose();
    _body.dispose();
    _test.dispose();
    _image.dispose();
    super.dispose();
  }

  Future<Map> _invoke(Map<String, dynamic> body) async {
    final token = await AdminIdentity.accessToken();
    if (token == null) throw StateError('Admin session unavailable.');
    final response = await Supabase.instance.client.functions
        .invoke(
          'viewer-notify',
          headers: {'Authorization': 'Bearer ' + token},
          body: body,
        )
        .timeout(const Duration(seconds: 35));
    return response.data as Map;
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
    } on FunctionException catch (error) {
      final details = error.details;
      if (mounted)
        setState(
          () => _status = details is Map && details['error'] is String
              ? details['error'] as String
              : 'Could not confirm the request. Check the report.',
        );
    } catch (_) {
      if (mounted)
        setState(
          () => _status = 'Could not confirm the request. Check the report.',
        );
    } finally {
      if (mounted)
        setState(() {
          _busy = false;
          _report = _load();
        });
    }
  }

  Future<void> _confirm(bool test) async {
    final title = _title.text.trim();
    final body = _body.text.trim();
    final destination = _destination;
    final device = test ? _test.text.trim() : null;
    final imageUrl = _image.text.trim();
    if (imageUrl.isNotEmpty) {
      final uri = Uri.tryParse(imageUrl);
      if (uri == null ||
          uri.scheme != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty ||
          imageUrl.contains(RegExp(r'\s'))) {
        setState(() => _status = 'Enter a direct HTTPS image URL.');
        return;
      }
    }
    if (title.isEmpty || body.isEmpty || device == '') {
      setState(
        () => _status = test
            ? 'Enter a title, message and Viewer test device code.'
            : 'Enter a title and message.',
      );
      return;
    }

    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(body),
              if (imageUrl.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(imageUrl, maxLines: 2, overflow: TextOverflow.ellipsis),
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
            onPressed: () => Navigator.pop(context, true),
            child: Text(test ? 'Send test' : 'Send to viewers'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    final key = (title, body, destination, device, imageUrl);
    await _run(() async {
      final response = await _invoke({
        'id': _requests.putIfAbsent(key, () => const Uuid().v4()),
        'title': title,
        'body': body,
        'destination': destination,
        if (imageUrl.isNotEmpty) 'imageUrl': imageUrl,
        if (device != null) 'testInstallation': device,
      });
      if (response['state'] != 'accepted')
        return 'The request is recorded. Check the report.';
      _requests.remove(key);
      return 'Firebase accepted the notification.';
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Viewer Notifications'),
          actions: [
            IconButton(
              tooltip: 'Refresh report',
              onPressed: () => setState(() => _report = _load()),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _title,
              enabled: !_busy,
              maxLength: 80,
              decoration: const InputDecoration(labelText: 'Title'),
            ),
            TextField(
              controller: _body,
              enabled: !_busy,
              maxLength: 240,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Message'),
            ),
            TextField(
              controller: _image,
              enabled: !_busy,
              maxLength: 1024,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'Image URL (Optional)',
              ),
            ),
            DropdownButtonFormField<String>(
              initialValue: _destination,
              decoration: const InputDecoration(labelText: 'Open in Viewer'),
              items: const [
                DropdownMenuItem(value: 'home', child: Text('Home')),
                DropdownMenuItem(value: 'live2', child: Text('Live 2')),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _destination = value ?? 'home'),
            ),
            TextField(
              controller: _test,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: 'Viewer test device code',
              ),
            ),
            Wrap(
              spacing: 12,
              children: [
                OutlinedButton(
                  onPressed: _busy ? null : () => _confirm(true),
                  child: const Text('Preview test'),
                ),
                FilledButton(
                  onPressed: _busy ? null : () => _confirm(false),
                  child: const Text('Preview announcement'),
                ),
              ],
            ),
            if (_status case final message?) Text(message),
            const Divider(),
            TextButton.icon(
              onPressed: _busy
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
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done)
                  return const LinearProgressIndicator();
                if (snapshot.hasError)
                  return const Text('Report unavailable. Tap Refresh.');
                final data = snapshot.data;
                if (data is! Map) return const Text('Report unavailable.');
                final campaigns =
                    (data['campaigns'] as List? ?? const []).whereType<Map>();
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
                              row['state'].toString(),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        ),
      );
}
