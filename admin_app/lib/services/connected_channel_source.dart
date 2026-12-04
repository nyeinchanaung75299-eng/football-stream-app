import 'function_gateway.dart';

class GithubMappingRequired implements Exception {
  const GithubMappingRequired(this.suggestedPath);
  final String? suggestedPath;
}

class ConnectedChannelSource {
  ConnectedChannelSource({this.source = 'darkbyte'});
  final String source;
  Future<Map<String, dynamic>> request(
    String action, [
    Map<String, dynamic> fields = const {},
  ]) async {
    final data = await FunctionGateway.invoke(
      'channel-source-sync',
      body: {
        'action': action,
        if (source != 'darkbyte') 'source': source,
        ...fields,
      },
    );
    if (data is! Map || data['ok'] != true) {
      if (data is Map && data['code'] == 'drm_required') {
        throw StateError(
          'This source needs a DRM configuration that is not provided. The saved channel was kept.',
        );
      }
      final code = data is Map ? data['code'] : null;
      if (code == 'github_mapping_required') {
        throw GithubMappingRequired(
          data is Map ? data['suggested_path']?.toString() : null,
        );
      }
      throw StateError(switch (code) {
        'invalid_source_backup' => 'Invalid backup or the source limit was reached.',
        'invalid_source_name' => 'Use a source name of up to 60 characters.',
        'built_in_source' =>
          'Built-in sources can be turned off in GitHub Sources.',
        'github_preview_failed' => 'Could not read the export. Check the public repo link, JSON path and fields.',
        'invalid_source' =>
          'This GitHub source could not be found. Refresh the list.',
        'empty_source' => 'The export has no readable entries yet.',
        'source_exists_or_full' =>
          'This source already exists or the 20-source limit has been reached.',
        _ => 'Channel source request failed.',
      });
    }
    return Map<String, dynamic>.from(data);
  }
}
