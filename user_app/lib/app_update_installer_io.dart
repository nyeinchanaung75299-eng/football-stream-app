import 'package:flutter/foundation.dart' show debugPrint;
import 'error_logging.dart';
import 'package:flutter/services.dart';
import 'apk_action.dart';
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
  ApkDownloadCancellation? cancellation,
}) async {
  final expected = expectedSha256.trim().toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(expected)) {
    throw const FormatException('Update manifest has an invalid SHA-256.');
  }
  final uri = Uri.tryParse(url);
  if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
    throw const FormatException('APK download requires a valid HTTPS URL.');
  }

  // V13: matches the manifest cap in app_update_service.dart.
  const maxBytes = 64 * 1024 * 1024;
  final dir = await (temporaryDirectory?.call() ?? getTemporaryDirectory());
  if (cancellation?.isCancelled == true) throw const ApkDownloadCancelled();
  final client = clientFactory?.call() ?? http.Client();
  // V14: the partial file is keyed by the expected hash, so an interrupted
  // download resumes across sessions and can never mix two releases.
  // Explicit cancel and hash mismatch still delete it (see finally).
  final file = File('${dir.path}/NCA-update-${expected.substring(0, 16)}.apk');
  var received = 0;
  int? total;
  var verified = false;
  var keepPartial = false;
  try {
    // Bound disk use: drop verified/partial files from other releases and
    // the pre-V14 unkeyed name.
    try {
      await for (final entry in dir.list()) {
        if (entry is File &&
            entry.path != file.path &&
            entry.uri.pathSegments.last.startsWith('NCA-update') &&
            entry.path.endsWith('.apk')) {
          await entry.delete();
        }
      }
    } catch (error) {
      debugPrint('[apk] stale update cleanup failed: $error');
    }
    if (await file.exists()) {
      received = await file.length();
      if (received > maxBytes) {
        await file.delete();
        received = 0;
      }
    }
    // A previous session may have finished downloading but not installed.
    if (received > 0) {
      final existing = await sha256.bind(file.openRead()).first;
      if (existing.toString().toLowerCase() == expected) {
        verified = true;
        onProgress?.call(1);
        await _deliver(file, action, sharePositionOrigin, deliverVerifiedFile,
            cancellation);
        return;
      }
    }
    for (var hashAttempt = 0; hashAttempt < 2; hashAttempt++) {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        if (cancellation?.isCancelled == true) {
          throw const ApkDownloadCancelled();
        }
        final request = http.AbortableRequest(
          'GET', uri, abortTrigger: cancellation?.signal,
        );
        request.headers['Accept'] = 'application/vnd.android.package-archive';
        request.headers['Cache-Control'] = 'no-cache';
        if (received > 0) request.headers['Range'] = 'bytes=$received-';

        final response = await client
            .send(request)
            .timeout(const Duration(seconds: 20));
        if (response.statusCode == 416 && received > 0) {
          // The object could have changed. Re-fetch from byte zero.
          received = 0;
          total = null;
          if (await file.exists()) await file.delete();
          if (attempt == 2) throw StateError('APK range no longer valid.');
          continue;
        }
        if (response.statusCode != 200 && response.statusCode != 206) {
          throw HttpException(
            'APK download failed (HTTP ${response.statusCode}).',
          );
        }

        final append = response.statusCode == 206;
        if (append) {
          final range = RegExp(
            r'^bytes (\d+)-(\d+)/(\d+)$',
          ).firstMatch(response.headers['content-range'] ?? '');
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

        final sink = file.openWrite(
          mode: append ? FileMode.append : FileMode.write,
        );
        try {
          await for (final chunk in response.stream.timeout(
            const Duration(seconds: 20),
          )) {
            sink.add(chunk);
            received += chunk.length;
            if (received > maxBytes) {
              throw StateError('APK download exceeds safe size.');
            }
            if (total != null && total > 0) {
              // Leave Cancel enabled until checksum verification finishes.
              onProgress?.call((received / total).clamp(0.0, 0.99).toDouble());
            } else {
              // V14: negative progress encodes bytes received when the
              // server gives no total, so the UI never sticks on Starting.
              onProgress?.call(-received.toDouble());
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
      logCaughtError('app_update_installer_io', error, stack);
        if (cancellation?.isCancelled == true) throw const ApkDownloadCancelled();
        // V-29: non-transient HTTP errors are not retried; transient
        // failures back off exponentially.
        final text = error.toString();
        final statusMatch = RegExp(r'HTTP (\d{3})').firstMatch(text);
        final status = statusMatch == null
            ? null
            : int.tryParse(statusMatch.group(1)!);
        if (status != null && status != 408 && status != 429 && status < 500) {
          keepPartial = received > 0;
          rethrow;
        }
        if (attempt < 2) {
          await Future<void>.delayed(
              Duration(milliseconds: 500 * (1 << attempt)));
        }
        if (attempt == 2) {
          // V14: keep the partial file so the next session resumes instead
          // of restarting from zero on a poor link.
          keepPartial = received > 0;
          rethrow;
        }
      }
    }

    if (received == 0) throw StateError('APK download was empty.');
    final digest = await sha256.bind(file.openRead()).first;
    if (cancellation?.isCancelled == true) throw const ApkDownloadCancelled();
    if (digest.toString().toLowerCase() != expected) {
      // V14: one full retry on hash mismatch (a resumed partial can be
      // corrupt in a way Range cannot repair); then fail closed.
      if (hashAttempt == 0) {
        // V3-45: keep the first half and range-resume the rest instead
        // of a full re-download; final SHA-256 still gates install.
        final length = await file.length();
        final keep = length ~/ 2;
        final raf = await file.open(mode: FileMode.append);
        await raf.truncate(keep);
        await raf.close();
        received = keep;
        total = null;
        continue;
      }
      throw StateError('Downloaded APK failed SHA-256 verification.');
    }
    verified = true;
    onProgress?.call(1);
    await _deliver(file, action, sharePositionOrigin, deliverVerifiedFile,
        cancellation);
    return;
    }
  } finally {
    client.close();
    // A verified APK may still be in use by the Android installer; it is
    // reused for the same hash and cleaned up when another release starts.
    // Cancelled/rejected files are deleted; a network-interrupted partial
    // is kept for cross-session resume (V14).
    if (!verified && !keepPartial && await file.exists()) await file.delete();
  }
}

Future<void> _deliver(
  File file,
  ApkAction action,
  Rect? sharePositionOrigin,
  Future<void> Function(String, ApkAction)? deliverVerifiedFile,
  ApkDownloadCancellation? cancellation,
) async {
  if (cancellation?.isCancelled == true) throw const ApkDownloadCancelled();
  if (deliverVerifiedFile != null) {
    await deliverVerifiedFile(file.path, action);
    return;
  }
  // Export only after hash verification. Android's document picker and
  // FileProvider require no photo/storage permission.
  if (action == ApkAction.save) {
    final savedPath = await FlutterFileDialog.saveFile(
      params: SaveFileDialogParams(
        sourceFilePath: file.path,
        fileName: 'NCA-update.apk',
      ),
    );
    // V-29: picker cancelled (null) keeps the verified APK for retry.
    if (savedPath != null && await file.exists()) await file.delete();
    return;
  }
  if (action == ApkAction.share) {
    final result = await SharePlus.instance.share(
      ShareParams(
        files: [
          XFile(
            file.path,
            mimeType: 'application/vnd.android.package-archive',
          ),
        ],
        title: 'NCA APK',
        sharePositionOrigin: sharePositionOrigin,
      ),
    );
    if (result.status == ShareResultStatus.unavailable) {
      throw StateError('APK sharing unavailable.');
    }
    // V-29: dismissed share sheet keeps the verified APK.
    if (result.status == ShareResultStatus.success &&
        await file.exists()) {
      await file.delete();
    }
    return;
  }
  final compatibility = await const MethodChannel('nca/apk_inspector')
      .invokeMethod<String>('validate', {'path': file.path});
  if (compatibility != 'ready') {
    throw StateError('APK compatibility: ${compatibility ?? 'invalid_apk'}');
  }
  if (cancellation?.isCancelled == true) throw const ApkDownloadCancelled();
  final openResult = await OpenFilex.open(
    file.path,
    type: 'application/vnd.android.package-archive',
  );
  if (openResult.type != ResultType.done) {
    throw StateError(
      'Could not open Android installer: ${openResult.message}',
    );
  }
  // Install: the Android installer reads the file asynchronously, so it is
  // kept until the next update download cleans it up (see above).
}
