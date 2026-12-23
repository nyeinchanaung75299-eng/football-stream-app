import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/error_logging.dart';
import '../services/line_share_payload.dart';
import 'line_share_sheet.dart';
import 'secret_text.dart';

String sourceSaveSummary(Map<String, dynamic> result) {
  final rows = result['lines'];
  final saved = (result['saved_count'] as num?)?.toInt() ?? 0;
  if (rows is! List ||
      rows.any((row) => row is! Map || !row.containsKey('already_present'))) {
    return '$saved saved';
  }
  final existing = rows.where((row) => row['already_present'] == true).length;
  return '${rows.length - existing} added · $existing already saved';
}

bool _requiresDrm(Map<String, dynamic> line) {
  final drm = '${line['drm_type'] ?? ''}'.toLowerCase();
  return line['configuration_status'] == 'requires_drm' ||
      (drm.isNotEmpty && drm != 'none' && drm != 'clear') ||
      '${line['key_id'] ?? ''}'.isNotEmpty ||
      '${line['key_data'] ?? ''}'.isNotEmpty;
}

class SourceQualitySheet extends StatefulWidget {
  const SourceQualitySheet(
      {super.key,
      required this.title,
      required this.lines,
      required this.onAdd,
      required this.onRefresh,
      required this.onTest,
      required this.onOpenMatch});
  final String title;
  final List<Map<String, dynamic>> lines;
  final Future<Map<String, dynamic>?> Function(List<Map<String, dynamic>>)
      onAdd;
  final VoidCallback onRefresh;
  final Future<void> Function(Map<String, dynamic>) onTest;
  final void Function(String) onOpenMatch;
  @override
  State<SourceQualitySheet> createState() => _SourceQualitySheetState();
}

class _SourceQualitySheetState extends State<SourceQualitySheet> {
  final selected = <int>{}, added = <int>{};
  bool working = false;
  final testing = <int>{};
  String? message, matchId;
  Future<void> add(List<int> indices) async {
    if (working) return;
    setState(() {
      working = true;
      message = null;
    });
    try {
      final result =
          await widget.onAdd([for (final i in indices) widget.lines[i]]);
      if (!mounted || result == null) return;
      setState(() {
        added.addAll(indices);
        selected.removeAll(indices);
        matchId = result['match_id']?.toString();
        message = sourceSaveSummary(result);
      });
    } catch (error, stack) {
      logCaughtError('source quality sheet', error, stack);
      if (mounted)
        setState(() => message =
            'Save was not confirmed. Your selection is kept. Retry uses the same request.');
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> copy(Map<String, dynamic> line, {bool details = false}) async {
    if ((details || lineHasSecret(line)) && !await confirmSecretCopy(context)) return;
    final text = details
        ? [
            'URL: ${line['url']}',
            for (final key in [
              'stream_type',
              'resolution',
              'referer',
              'origin',
              'key_id',
              'key_data'
            ])
              if ('${line[key] ?? ''}'.isNotEmpty) '$key: ${line[key]}'
          ].join('\n')
        : '${line['url']}';
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted)
        setState(
            () => message = details ? 'Details copied ✓' : 'Link copied ✓');
    } catch (error, stack) {
      logCaughtError('source quality sheet', error, stack);
      if (mounted)
        setState(
            () => message = 'Copy failed. Open Details to select the link.');
    }
  }

  void details(Map<String, dynamic> line) => showDialog<void>(
      context: context,
      builder: (dialog) => AlertDialog(
              title: const Text('Line details'),
              content: SingleChildScrollView(
                  child: Column(mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start, children: [
                SecretText(label: 'URL', value: '${line['url']}'),
                for (final key in ['stream_type','resolution'])
                  if ('${line[key] ?? ''}'.isNotEmpty) Text('$key: ${line[key]}'),
                for (final key in ['referer','origin','key_id','key_data'])
                  if ('${line[key] ?? ''}'.isNotEmpty)
                    SecretText(label: key, value: '${line[key]}'),
                Text('Playlist: ${line['media_verified'] == true ? 'checked' : 'not verified'}'),
                const Text('Video: not verified on this device'),
              ])),
              actions: [
                PopupMenuButton<String>(
                    tooltip: 'Copy line',
                    icon: const Icon(Icons.copy),
                    onSelected: (field) async {
                      final normalized = {...line, 'stream_url': line['url']};
                      if (field == 'telegram') {
                        await showLineShareSheet(
                            dialog, LineSharePayload(widget.title, [normalized]));
                        return;
                      }
                      final text = field == 'all'
                          ? LineSharePayload.details(normalized)
                          : '${normalized[field] ?? ''}';
                      if ((field == 'all' || const {'referer','origin','key_id','key_data','stream_url'}.contains(field)) &&
                          !await confirmSecretCopy(dialog)) return;
                      try {
                        await Clipboard.setData(ClipboardData(text: text));
                        if (mounted)
                          setState(() => message = 'Copied ✓');
                      } catch (error, stackTrace) {
                        logCaughtError('copy line detail', error, stackTrace);
                        if (mounted)
                          setState(() => message = 'Copy failed.');
                      }
                    },
                    itemBuilder: (_) => [
                          const PopupMenuItem(
                              value: 'stream_url',
                              child: Text('Copy stream URL')),
                          const PopupMenuItem(
                              value: 'all',
                              child: Text('Copy all line details')),
                          const PopupMenuItem(
                              value: 'telegram',
                              child: Text('Share to Telegram')),
                          for (final pair in const {
                            'referer': 'Referer',
                            'origin': 'Origin',
                            'key_id': 'Key ID',
                            'key_data': 'Key Data',
                          }.entries)
                            if ('${line[pair.key] ?? ''}'.isNotEmpty)
                              PopupMenuItem(
                                  value: pair.key,
                                  child: Text('Copy ${pair.value}')),
                        ]),
                TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('Close'))
              ]));
  @override
  Widget build(BuildContext context) => SafeArea(
      child: ConstrainedBox(
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * .88),
          child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Select Stream Quality',
                        style: Theme.of(context).textTheme.titleLarge),
                    Text(widget.title),
                    const SizedBox(height: 8),
                    const Text('Choose lines, then confirm the NCA match.',
                        style: TextStyle(fontSize: 12)),
                    Wrap(spacing: 8, children: [
                      TextButton(
                          onPressed: working
                              ? null
                              : () => setState(() {
                                    // A2-24: only visible (first 50),
                                    // not-yet-added, non-DRM lines.
                                    selected.clear();
                                    for (var i = 0;
                                        i < widget.lines.length && i < 50;
                                        i++) {
                                      if (!added.contains(i) &&
                                          !_requiresDrm(widget.lines[i])) {
                                        selected.add(i);
                                      }
                                    }
                                  }),
                          child: const Text('Select all')),
                      TextButton.icon(
                          onPressed: working ? null : widget.onRefresh,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Refresh links'))
                    ]),
                    if (widget.lines.length > 50)
                      Text('Showing first 50 of ${widget.lines.length} lines',
                          style: const TextStyle(fontSize: 12)),
                    if (working) const LinearProgressIndicator(),
                    if (message != null)
                      Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(message!)),
                    for (var i = 0; i < widget.lines.length && i < 50; i++)
                      Builder(builder: (context) {
                        final line = widget.lines[i];
                        return Card(
                            margin: const EdgeInsets.only(bottom: 8),
                            child: Padding(
                                padding: const EdgeInsets.all(10),
                                child: Column(children: [
                                  Row(children: [
                                    Checkbox(
                                        value: selected.contains(i),
                                        onChanged: working
                                            ? null
                                            : (value) => setState(() {
                                                  value == true
                                                      ? selected.add(i)
                                                      : selected.remove(i);
                                                })),
                                    Expanded(
                                        child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                          Text(
                                              '${line['label'] ?? 'Stream'} • ${line['stream_type'] ?? 'auto'}',
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.w800)),
                                          Text(maskedUrlLabel(line['url']),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                  fontSize: 12)),
                                          for (final field in ['resolution'])
                                            if ('${line[field] ?? ''}'
                                                .isNotEmpty)
                                              Text('$field: ${line[field]}',
                                                  maxLines: 1,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: const TextStyle(
                                                      fontSize: 12)),
                                          if (_requiresDrm(line))
                                            const Text(
                                                'Not tested · DRM player required'),
                                          Text(
                                              added.contains(i)
                                                  ? 'Added ✓'
                                                  : '${line['health_status'] ?? 'unknown'} • Video not verified',
                                              style: const TextStyle(
                                                  fontSize: 12)),
                                        ])),
                                  ]),
                                  Wrap(
                                      spacing: 8,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        IconButton(
                                            tooltip: 'Copy video URL',
                                            onPressed: () => copy(line),
                                            icon:
                                                const Icon(Icons.copy_rounded)),
                                        FilledButton(
                                            onPressed:
                                                working ? null : () => add([i]),
                                            child: Text(added.contains(i)
                                                ? 'Update'
                                                : 'Add')),
                                        TextButton(
                                            onPressed: () => details(line),
                                            child: const Text('Details')),
                                        TextButton(
                                            onPressed: working ||
                                                    _requiresDrm(line) ||
                                                    testing.contains(i)
                                                ? null
                                                : () async {
                                                    setState(
                                                        () => testing.add(i));
                                                    try {
                                                      await widget.onTest(line);
                                                    } catch (error, stack) {
                                                      logCaughtError('source quality sheet', error, stack);
                                                      if (mounted)
                                                        setState(() => message =
                                                            'Could not open this video. Retry or refresh links.');
                                                    } finally {
                                                      if (mounted)
                                                        setState(() =>
                                                            testing.remove(i));
                                                    }
                                                  },
                                            child: const Text('Test video'))
                                      ]),
                                ])));
                      }),
                    if (widget.lines.length > 50)
                      Text('Showing first 50 of ${widget.lines.length} lines. Refresh/filter to narrow.',
                          style: const TextStyle(fontSize: 12)),
                    if (selected.isNotEmpty)
                      FilledButton.icon(
                          onPressed: working
                              ? null
                              : () => add(selected.toList()..sort()),
                          icon: const Icon(Icons.playlist_add),
                          label: Text('Add selected (${selected.length})')),
                    if (matchId != null)
                      OutlinedButton.icon(
                          onPressed: working
                              ? null
                              : () => widget.onOpenMatch(matchId!),
                          icon: const Icon(Icons.edit),
                          label: const Text('Open match in Controls')),
                    TextButton(
                        onPressed:
                            working ? null : () => Navigator.pop(context),
                        child: const Text('Close')),
                  ]))));
}
