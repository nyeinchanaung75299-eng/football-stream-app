import 'dart:async';

import 'package:flutter/foundation.dart';

typedef SourceLines = List<Map<String, dynamic>>;

/// Publishes the first usable anchor without waiting for unrelated anchors.
/// Later batches append, so a line already shown keeps its index and identity.
class SourceLineLoader extends ChangeNotifier {
  SourceLineLoader({
    required this._anchors,
    required this._compare,
    this.maxConcurrent = 2,
    this.enoughLines = 4,
  });

  /// V5: cap concurrent anchor extraction POSTs; rooms with many anchors
  /// must not fire an unbounded storm (largely on Vercel for no-VPN users).
  final int maxConcurrent;

  /// Once this many usable lines exist, queued anchors are not started.
  final int enoughLines;

  final List<Future<SourceLines> Function()> _anchors;
  final Comparator<Map<String, dynamic>> _compare;
  final _first = Completer<SourceLines?>();
  final _settled = Completer<SourceLines?>();
  final _rows = <Map<String, dynamic>>[];
  final _seen = <String>{};
  var _active = true;
  var _started = false;
  var _remaining = 0;
  var _nextAnchor = 0;
  var _running = 0;
  var _succeeded = false;
  Object? _lastError;
  StackTrace? _lastStack;

  SourceLines get rows => List.unmodifiable(_rows);
  bool get loading => _active && _remaining > 0;
  bool get cancelled => !_active;
  Future<SourceLines?> get firstUsable => _first.future;
  Future<SourceLines?> get settled => _settled.future;

  void start() {
    if (_started || !_active) return;
    _started = true;
    _remaining = _anchors.length;
    if (_remaining == 0) {
      _finish();
      return;
    }
    _pump();
  }

  void _pump() {
    if (!_active) return;
    if (_rows.length >= enoughLines && _nextAnchor < _anchors.length) {
      // Enough usable lines: do not start queued extraction POSTs.
      // In-flight anchors still settle normally.
      _remaining -= _anchors.length - _nextAnchor;
      _nextAnchor = _anchors.length;
      if (_remaining == 0) _finish();
      notifyListeners();
      return;
    }
    while (_active &&
        _running < maxConcurrent &&
        _nextAnchor < _anchors.length) {
      _running++;
      unawaited(_load(_anchors[_nextAnchor++]));
    }
  }

  Future<void> _load(Future<SourceLines> Function() load) async {
    try {
      final batch = await load();
      if (!_active) return;
      _succeeded = true;
      final additions = <Map<String, dynamic>>[];
      for (final row in batch) {
        final url = (row['stream_url'] ?? row['url'])?.toString().trim() ?? '';
        if (url.isEmpty) continue;
        // V5: dedupe by normalised URL + quality, not ID alone (same URL
        // under different IDs duplicated; same ID at another quality was
        // dropped). Protected /p/<token>/ URLs normalise across route
        // hosts so Cloudflare/Vercel copies of one line dedupe.
        final uri = Uri.tryParse(url);
        final normalised = uri != null && uri.path.startsWith('/p/')
            ? uri.path
            : url;
        final quality =
            (row['resolution'] ?? row['label'] ?? row['stream_type'] ?? '')
                .toString()
                .trim()
                .toLowerCase();
        // V2-10: header/key/language differences are distinct lines.
        final headers = row['headers'];
        String hv(String n) => headers is Map
            ? (headers[n] ?? headers[n.toLowerCase()] ?? '').toString()
            : '';
        final identity = 'url:$normalised|$quality'
            '|${hv('Referer')}${row['referer'] ?? ''}'
            '|${hv('Origin')}${row['origin'] ?? ''}'
            '|${hv('User-Agent')}${row['userAgent'] ?? row['user_agent'] ?? ''}'
            '|${row['keyId'] ?? row['key_id'] ?? ''}'
            '|${row['clearkeyLicenseUrl'] ?? row['clearkey_license_url'] ?? ''}'
            '|${row['language'] ?? row['audioLanguage'] ?? ''}';
        if (_seen.add(identity)) additions.add(row);
      }
      additions.sort(_compare);
      _rows.addAll(additions);
      if (_rows.isNotEmpty && !_first.isCompleted) {
        _first.complete(rows);
      }
    } catch (error, stack) {
      if (!_active) return;
      _lastError = error;
      _lastStack = stack;
    } finally {
      _running--;
      if (_active) {
        _remaining--;
        if (_remaining == 0) {
          _finish();
        } else {
          _pump();
        }
        notifyListeners();
      }
    }
  }

  void _finish() {
    if (!_first.isCompleted) {
      if (!_succeeded && _lastError != null) {
        _first.completeError(_lastError!, _lastStack);
      } else {
        // Every successful response was empty: preserve that result rather
        // than treating it as a reason to revive cached/mirrored lines.
        _first.complete(rows);
      }
    }
    if (!_settled.isCompleted) _settled.complete(rows);
  }

  /// HTTP requests retain their existing bounded timeouts. Cancelling stops
  /// publication immediately and safely ignores requests that finish later.
  void cancel() {
    if (!_active) return;
    _active = false;
    if (!_first.isCompleted) _first.complete(null);
    if (!_settled.isCompleted) _settled.complete(null);
  }

  @override
  void dispose() {
    cancel();
    super.dispose();
  }
}
