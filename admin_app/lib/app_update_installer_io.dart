import 'services/error_logging.dart';
import 'package:flutter/services.dart';
import 'apk_action.dart';
import 'dart:ui' show Rect;
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:flutter_file_dialog/flutter_file_dialog.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';

/// Resume incomplete downloads with a verified HTTP range. If a server ignores
/// Range and returns 200, restart the file rather than mixing APK versions.
/// The SHA-256 release manifest remains the final install gate.
Future<void> downloadAndInstallApk(
  String url, {
  required String expectedSha256,
  ApkAction action = ApkAction.install,
  Rect? sharePositionOrigin,
  http.Client Function()? clientFactory,
  Future<Directory> Function()? temporaryDirectory,
  Future<void> Function(String, ApkAction)? deliverVerifiedFile,
  void Function(double value)? onProgress,
  bool Function()? isCancelled,
}) async {
  final expected = expectedSha256.trim().toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
    throw const FormatException('Update manifest has an invalid SHA-256.');
  }
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
    throw const FormatException('APK download requires a valid HTTPS URL.');
  }

  const maxBytes = 45 * 1024 * 1024;
  final client = clientFactory?.call() ?? http.Client();
  final dir = await (temporaryDirectory?.call() ?? getTemporaryDirectory());
  // Partial file is keyed by the expected hash so a later call can resume
  // the same release but never mixes bytes from another one (A-33).
  final partial = File('${dir.path}/NCA-admin-update-${expected.substring(0, 12)}.part');
  final file = File('${dir.path}/NCA-admin-update.apk');
  var received = await partial.exists() ? await partial.length() : 0;
  if (received > maxBytes) {
    await partial.delete();
    received = 0;
  }
  int? total;
  // A2-33: overall deadline; cancellation is terminal, never retried.
  final deadline = DateTime.now().add(const Duration(minutes: 10));
  bool cancelled() => isCancelled?.call() == true;
  try {
    for (var attempt = 0; attempt < 3; attempt++) {
      if (cancelled()) throw StateError('APK download cancelled.');
      if (DateTime.now().isAfter(deadline)) {
        throw StateError('APK download timed out. Try again.');
      }
      try {
        final request = http.Request('GET', uri);
        request.headers['Accept'] = 'application/vnd.android.package-archive';
        request.headers['Cache-Control'] = 'no-cache';
        if (received > 0) request.headers['Range'] = 'bytes=$received-';

        final response = await client.send(request).timeout(
              const Duration(seconds: 20),
            );
        if (response.statusCode == 416 && received > 0) {
          // The object could have changed. Re-fetch from byte zero.
          received = 0;
          total = null;
          if (await partial.exists()) await partial.delete();
          if (attempt == 2) throw StateError('APK range no longer valid.');
          continue;
        }
        if (response.statusCode != 200 && response.statusCode != 206) {
          throw HttpException(
              'APK download failed (HTTP ${response.statusCode}).');
        }

        final append = response.statusCode == 206;
        if (append) {
          final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
              .firstMatch(response.headers['content-range'] ?? '');
          if (range == null || int.parse(range.group(1)!) != received) {
            throw const FormatException('APK resume response is invalid.');
          }
          total = int.parse(range.group(3)!);
        } else {
          // A server without Range support returns a complete response.
          received = 0;
          total = response.contentLength;
        }
        if (total != null && (total <= 0 || total > maxBytes)) {
          throw StateError('APK download size is outside the safe limit.');
        }

        final sink = partial.openWrite(
          mode: append ? FileMode.append : FileMode.write,
        );
        try {
          await for (final chunk in response.stream.timeout(
            const Duration(seconds: 20),
          )) {
            if (cancelled()) {
              throw StateError('APK download cancelled.');
            }
            if (DateTime.now().isAfter(deadline)) {
              throw StateError('APK download timed out. Try again.');
            }
            sink.add(chunk);
            received += chunk.length;
            if (received > maxBytes) {
              throw StateError('APK download exceeds safe size.');
            }
            if (total != null && total > 0) {
              onProgress?.call((received / total).clamp(0.0, 1.0).toDouble());
            }
          }
          await sink.flush();
        } finally {
          await sink.close();
        }
        if (total != null && received != total) {
          throw StateError('APK download was incomplete.');
        }
        break;
      } catch (error, stack) {
        logCaughtError('app update installer io', error, stack);
        // A2-33: cancel/deadline are terminal.
        if (cancelled() || DateTime.now().isAfter(deadline)) rethrow;
        // Transient network/idle failure: keep received bytes and retry with
        // a matching Content-Range. A hash mismatch never starts an install.
        if (attempt == 2) rethrow;
      }
    }

    if (received == 0) throw StateError('APK download was empty.');
    final digest = await sha256.bind(partial.openRead()).first;
    if (digest.toString().toLowerCase() != expected) {
      await partial.delete();
      throw StateError('Downloaded APK failed SHA-256 verification.');
    }
    if (await file.exists()) await file.delete();
    await partial.rename(file.path);
    onProgress?.call(1);
    if (deliverVerifiedFile != null) {
      await deliverVerifiedFile(file.path, action);
      return;
    }
    Future<void> cleanup() async {
      try {
        if (await file.exists()) await file.delete();
      } catch (error) { logCaughtError('admin apk install', error); }
    }
    // Export only after hash verification. Android's document picker and
    // FileProvider require no photo/storage permission.
    if (action == ApkAction.save) {
      await FlutterFileDialog.saveFile(
          params: SaveFileDialogParams(
              sourceFilePath: file.path, fileName: 'NCA-admin-update.apk'));
      await cleanup();
      return;
    }
    if (action == ApkAction.share) {
      final result = await SharePlus.instance.share(ShareParams(files: [
        XFile(file.path, mimeType: 'application/vnd.android.package-archive')
      ], title: 'NCA-admin APK', sharePositionOrigin: sharePositionOrigin));
      if (result.status == ShareResultStatus.unavailable)
        throw StateError('APK sharing unavailable.');
      await cleanup();
      return;
    }
    final compatibility = await const MethodChannel('nca/apk_inspector')
        .invokeMethod<String>('validate', {'path': file.path});
    if (compatibility != 'ready') {
      throw StateError('APK compatibility: ' + (compatibility ?? 'invalid_apk'));
    }
    final openResult = await OpenFilex.open(
      file.path,
      type: 'application/vnd.android.package-archive',
    );
    if (openResult.type != ResultType.done) {
      throw StateError(
          'Could not open Android installer: ${openResult.message}');
    }
  } finally {
    client.close();
    // A failed or incomplete file must never be offered to another update.
    // Each new update starts from a fresh temporary file.
  }
}
