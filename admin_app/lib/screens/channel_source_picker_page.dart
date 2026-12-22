import 'package:flutter/material.dart';
import '../services/error_logging.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/channel_source_service.dart';
import '../widgets/channel_search_field.dart';
import '../widgets/admin_feedback.dart';

class ChannelSourcePickerPage extends StatefulWidget {
  const ChannelSourcePickerPage({super.key});
  @override
  State<ChannelSourcePickerPage> createState() =>
      _ChannelSourcePickerPageState();
}

class _ChannelSourcePickerPageState extends State<ChannelSourcePickerPage> {
  final search = TextEditingController();
  late final service = ChannelSourceService(Supabase.instance.client);
  late Future<List<Map<String, dynamic>>> catalog = service.list();
  Future<List<Map<String, dynamic>>>? _guide;
  String? openingId;

  bool _guideFailed = false;
  @override
  void initState() {
    super.initState();
    _guide = _loadGuide();
  }

  void _retryAll() {
    // A2-36: retry reloads BOTH catalog and TV guide.
    setState(() {
      catalog = service.list();
      _guideFailed = false;
      _guide = _loadGuide();
    });
  }

  Future<List<Map<String, dynamic>>> _loadGuide() async {
    _guideFailed = false;
    try {
      return await service.listEpgFixtureChannels();
    } catch (error, stack) {
      logCaughtError('channel source picker page', error, stack);
      _guideFailed = true;
      return <Map<String, dynamic>>[];
    }
  }

  Widget _channelResults(List<Map<String, dynamic>> rows) {
    if (rows.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(search.text.trim().isEmpty
              ? 'No channels yet.'
              : 'No matching channels or verified TV schedule.'),
          if (search.text.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () => setState(() => search.clear()),
              child: const Text('Clear search'),
            ),
          ],
        ]),
      );
    }
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 0),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Semantics(
            liveRegion: true,
            child: Text('${rows.length} ${rows.length == 1 ? 'channel' : 'channels'}',
                style: const TextStyle(fontSize: 12)),
          ),
        ),
      ),
      Expanded(child: ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final row = rows[index];
        final image = row['image_url']?.toString() ?? '';
        final fixture = row['epg_fixture']?.toString();
        return Card(
          child: ListTile(
            enabled: openingId == null,
            leading: image.startsWith('https://')
                ? Image.network(image, cacheWidth: 104,
                    width: 52,
                    height: 42,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Icon(Icons.tv))
                : const Icon(Icons.tv),
            title: Text(row['name']?.toString() ?? 'Channel'),
            subtitle: Text(fixture == null
                ? '${row['category'] ?? ''}${row['is_active'] == false ? ' • Hidden' : ''}'
                : 'EPG • $fixture${row['is_active'] == false ? ' • Hidden' : ''}'),
            trailing: openingId == row['id'].toString()
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.add_link),
            onTap: () => choose(row),
          ),
        );
      },
    )),
    ]);
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> choose(Map<String, dynamic> row) async {
    if (openingId != null) return;
    if (row['is_active'] == false) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Hidden channel'),
          content: const Text(
              'This channel is hidden/inactive. Use its line anyway?'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Use line')),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => openingId = row['id'].toString());
    try {
      final selected = await service.select(row);
      if (mounted) Navigator.of(context).pop(selected);
    } catch (error, stack) {
      logCaughtError('channel source picker page', error, stack);
      if (mounted) {
        (ScaffoldMessenger.of(context)..hideCurrentSnackBar()).showSnackBar(
          const SnackBar(
              content: Text(
                  'Could not load this channel. Try another channel or retry.')),
        );
      }
    } finally {
      if (mounted) setState(() => openingId = null);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Choose channel'),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(64),
            child: ChannelSearchField(
              controller: search,
              onChanged: (value) {
                setState(() {});
              },
            ),
          ),
        ),
        body: AdminMaxWidth(child: FutureBuilder<List<Map<String, dynamic>>>(
          future: catalog,
          builder: (context, snapshot) {
            if (snapshot.hasError && !snapshot.hasData) {
              return AdminErrorPanel(
                message: 'Could not load channels. Check your connection and retry.',
                onRetry: _retryAll,
                retryLabel: 'Retry loading channels',
              );
            }
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final query = search.text.trim();
            if (query.isEmpty) {
              return _channelResults(snapshot.data!);
            }
            return FutureBuilder<List<Map<String, dynamic>>>(
              future: _guide,
              builder: (context, guideSnapshot) {
                final rows = searchChannelsWithEpg(
                    snapshot.data!, guideSnapshot.data ?? [], query);
                if (rows.isEmpty && !guideSnapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (_guideFailed) {
                  return Column(children: [
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Row(children: [
                        const Expanded(
                          child: Text(
                              'TV schedule search unavailable. Channel name search still works.',
                              style: TextStyle(fontSize: 12)),
                        ),
                        TextButton(
                            onPressed: _retryAll,
                            child: const Text('Retry')),
                      ]),
                    ),
                    Expanded(child: _channelResults(rows)),
                  ]);
                }
                return _channelResults(rows);
              },
            );
          },
        )),
      );
}
