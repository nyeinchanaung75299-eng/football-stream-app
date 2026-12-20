import 'dart:convert';

import 'function_gateway.dart';

class SystemMonitorService {
  static Future<Map<String, dynamic>> load() async {
    final response = await FunctionGateway.invoke('system-monitor',
        body: const {'action': 'summary'});
    if (response is! Map || response['services'] is! List) {
      throw StateError('Monitoring response was incomplete.');
    }
    return Map<String, dynamic>.from(response);
  }

  static Future<void> connect(
      String provider, Map<String, String> config, String secret) async {
    final response = await FunctionGateway.invoke('system-monitor',
        avoidVercel: true,
        body: {
          'action': 'connect',
          'provider': provider,
          'config': config,
          'secret': secret.trim()
        });
    if (response is! Map || response['ok'] != true) {
      throw StateError('The service could not be connected.');
    }
  }

  // Export counts/status only, without stack traces or user/session IDs.
  static Map<String, dynamic> exportSummary(Map<String, dynamic> data) {
    Map asMap(Object? v) => v is Map ? v : const {};
    List asList(Object? v) => v is List ? v : const [];
    return {
      'version': 1,
      'generatedAt': data['generatedAt'],
      'windowHours': data['windowHours'],
      'services': [
        for (final raw in asList(data['services']))
          if (raw is Map)
            {
              'service': raw['id'],
              'state': raw['state'],
              'collectedAt': raw['collectedAt'],
              if (raw['metrics'] is Map) 'metrics': raw['metrics'],
              if (raw['events'] is List) 'events': raw['events'],
              if (raw['timing'] is Map)
                'timing': {
                  'state': asMap(raw['timing'])['state'],
                  'rows': asMap(raw['timing'])['rows'],
                },
              if (raw['runs'] is List)
                'builds': [
                  for (final r in asList(raw['runs']))
                    if (r is Map)
                      {
                        'workflow': r['workflow'],
                        'state': r['state'],
                        'sha': r['sha']
                      },
                ],
            },
      ],
      if (data['streams'] is Map)
        'streamHealth': {
          'counts': asMap(data['streams'])['counts'],
          'total': asMap(data['streams'])['total'],
          'truncated': asMap(data['streams'])['truncated'],
        },
    };
  }

  static String reportJson(Map<String, dynamic> data) =>
      const JsonEncoder.withIndent('  ').convert(exportSummary(data));

  static String reportCsv(Map<String, dynamic> data) {
    String cell(Object? v) {
      var text = (v ?? '').toString();
      // CSV formula injection guard (A-27).
      if (RegExp(r'^[=+\-@\t\r]').hasMatch(text)) text = "'$text";
      return '"${text.replaceAll('"', '""')}"';
    }
    final lines = <String>['service,state,metric,value,collected_at'];
    for (final s in exportSummary(data)['services'] as List) {
      final metrics = s['metrics'] is Map
          ? Map<String, dynamic>.from(s['metrics'] as Map)
          : <String, dynamic>{};
      for (final e in (s['events'] as List? ?? const [])) {
        if (e is! Map) continue;
        metrics[e['event'].toString()] = e['count'];
        metrics['${e['event']} affected users'] = e['affectedUsers'];
      }
      final timingRows =
          s['timing'] is Map ? (s['timing'] as Map)['rows'] : null;
      for (final t in (timingRows as List? ?? const [])) {
        if (t is! Map) continue;
        final label =
            '${t['event']} ${t['phase']} ${t['app']} ${t['platform']}';
        metrics['$label samples'] = t['samples'];
        metrics['$label p50 ms'] = t['p50Ms'];
        metrics['$label p95 ms'] = t['p95Ms'];
      }
      if (metrics.isEmpty) metrics['status'] = s['state'];
      for (final entry in metrics.entries) {
        lines.add([
          s['service'],
          s['state'],
          entry.key,
          entry.value,
          s['collectedAt']
        ].map(cell).join(','));
      }
    }
    return lines.join('\n');
  }
}
