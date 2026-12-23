import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/error_logging.dart';
import '../services/line_share_payload.dart';
import 'secret_text.dart';

Future<void> showLineShareSheet(
        BuildContext context, LineSharePayload payload) =>
    showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => LineShareSheet(payload: payload));

class LineShareSheet extends StatefulWidget {
  const LineShareSheet({super.key, required this.payload});
  final LineSharePayload payload;
  @override
  State<LineShareSheet> createState() => _LineShareSheetState();
}

class _LineShareSheetState extends State<LineShareSheet> {
  bool working = false;
  String? error;
  bool copied = false;
  bool _reveal = false;
  Timer? _revealTimer;
  @override void dispose() { _revealTimer?.cancel(); super.dispose(); }
  bool includeKeys = false; // keys off by default (A-84)
  bool includeHeaders = false; // headers off by default too (T3-6)
  LineSharePayload get payload => widget.payload
      .filtered(includeKeys: includeKeys, includeHeaders: includeHeaders);

  Rect _anchor() {
    final box = context.findRenderObject() as RenderBox?;
    return box == null
        ? const Rect.fromLTWH(0, 0, 1, 1)
        : box.localToGlobal(Offset.zero) & box.size;
  }

  Future<bool> _confirmSecrets() async {
    if (!payload.containsSecrets) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Contains stream keys'),
        content: const Text(
            'This export contains ClearKey/referer details. Anyone who '
            'receives it can use these lines. Share only with people you '
            'trust, as a file — never as a link.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Share file')),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _export() async {
    if (working || !await _confirmSecrets()) return;
    if (!mounted) return;
    setState(() {
      working = true;
      error = null;
    });
    try {
      // Private cache/FileProvider on Android; Web Share where supported,
      // browser download otherwise. No storage/media permission is required.
      final result = await SharePlus.instance.share(ShareParams(
        files: [
          XFile.fromData(Uint8List.fromList(utf8.encode(payload.text)),
              mimeType: 'text/plain')
        ],
        fileNameOverrides: [payload.filename],
        title: payload.matchName,
        sharePositionOrigin: _anchor(),
      ));
      // Browsers cannot report the selected target or whether the user sent.
      if (!kIsWeb &&
          mounted &&
          result.status == ShareResultStatus.unavailable) {
        setState(() =>
            error = 'File sharing is unavailable here. Use Copy all below.');
      }
    } catch (caught, stack) {
      logCaughtError('line share', caught, stack);
      if (mounted)
        setState(() => error = 'Could not share the file. Use Copy all below.');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> _telegram() async {
    if (working) return;
    // T1: payloads with keys/referer never get a t.me URL; they go as a
    // confirmed .txt file export instead.
    final uri = payload.telegramUri;
    if (uri == null) return _export();
    // Call directly from the tap before any await, preserving the browser's
    // user activation. Telegram chooses the chat; no bot sends on our behalf.
    setState(() {
      working = true;
      error = null;
    });
    try {
      final opened = await launchUrl(uri,
          mode: kIsWeb
              ? LaunchMode.platformDefault
              : LaunchMode.externalApplication,
          webOnlyWindowName: '_blank');
      if (!opened && mounted)
        setState(() =>
            error = 'Could not open Telegram. Use Copy all or Export .txt.');
    } catch (caught, stack) {
      logCaughtError('line share', caught, stack);
      if (mounted)
        setState(() =>
            error = 'Could not open Telegram. Use Copy all or Export .txt.');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
          child: Padding(
        padding: EdgeInsets.fromLTRB(
            16, 0, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
                widget.payload.lines.length == 1
                    ? 'Share line'
                    : 'Share all lines',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(widget.payload.matchName),
            if (widget.payload.hasKeys)
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Include DRM keys'),
                subtitle: const Text('Off by default — keys are secrets'),
                value: includeKeys,
                onChanged: (v) => setState(() { includeKeys = v; copied = false; }),
              ),
            if (widget.payload.hasHeaders)
              SwitchListTile.adaptive(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('Include Referer/Origin'),
                subtitle: const Text('Off by default — headers are secrets'),
                value: includeHeaders,
                onChanged: (v) => setState(() { includeHeaders = v; copied = false; }),
              ),
            const SizedBox(height: 12),
            Flexible(
                child: SingleChildScrollView(
                    child: SelectableText(
                        _reveal ? payload.text : payload.maskedText))),
            if (payload.hasSecrets)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () => setState(() {
                    _reveal = !_reveal;
                    _revealTimer?.cancel();
                    if (_reveal) {
                      _revealTimer = Timer(const Duration(seconds: 15), () {
                        if (mounted) setState(() => _reveal = false);
                      });
                    }
                  }),
                  icon: Icon(
                      _reveal ? Icons.visibility_off : Icons.visibility),
                  label: Text(_reveal ? 'Hide secrets' : 'Show secrets'),
                ),
              ),
            const SizedBox(height: 12),
            if (payload.containsSecrets)
              const Text(
                'Contains stream secrets: shared as a .txt file only, '
                'never as a Telegram link.',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            Text(payload.telegramUri == null
                ? 'Details will be shared as a .txt file. Choose Telegram in the share sheet.'
                : 'Choose a Telegram chat, then tap Send.'),
            if (error != null)
              Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error!,
                      style: TextStyle(
                          color: Theme.of(context).colorScheme.error))),
            const SizedBox(height: 12),
            FilledButton.icon(
                onPressed: working ? null : _telegram,
                icon: const Icon(Icons.send),
                label: const Text('Share to Telegram')),
            Row(children: [
              Expanded(
                  child: OutlinedButton.icon(
                      onPressed: () async {
                        if (payload.hasSecrets &&
                            !await confirmSecretCopy(context)) {
                          return;
                        }
                        try {
                          await Clipboard.setData(
                              ClipboardData(text: payload.text));
                          if (mounted)
                            setState(() {
                              error = null;
                              copied = true;
                            });
                        } catch (caught, stack) {
                          logCaughtError('line share', caught, stack);
                          if (mounted)
                            setState(() => error =
                                'Select the preview text above to copy it manually.');
                        }
                      },
                      icon: const Icon(Icons.copy),
                      label: Text(copied ? 'Copied ✓' : 'Copy all'))),
              const SizedBox(width: 8),
              Expanded(
                  child: OutlinedButton.icon(
                      onPressed: working ? null : _export,
                      icon: const Icon(Icons.description_outlined),
                      label: const Text('Export .txt'))),
            ]),
            if (widget.payload.hasSecrets)
              TextButton(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(
                        text: widget.payload.textWithoutKeys));
                    if (mounted) setState(() => copied = true);
                  },
                  child: const Text('Copy without keys/headers')),
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel')),
          ],
        ),
      ));
}
