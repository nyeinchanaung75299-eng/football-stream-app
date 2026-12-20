import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:football_viewer/app_update_installer_io.dart';
import 'package:football_viewer/apk_action.dart';

void main() {
  test('cancelled APK is removed and never delivered', () async {
    final dir = await Directory.systemTemp.createTemp('cancelled-apk-test');
    addTearDown(() => dir.delete(recursive: true));
    final cancellation = ApkDownloadCancellation();
    var requested = 0;
    await expectLater(
      downloadAndInstallApk(
        'https://release.example/app.apk',
        expectedSha256: sha256.convert([1, 2, 3]).toString(),
        temporaryDirectory: () async => dir,
        clientFactory: () => MockClient((_) async {
          requested++;
          return http.Response.bytes([1, 2, 3], 200, headers: {'content-length': '3'});
        }),
        cancellation: cancellation,
        onProgress: (_) => cancellation.cancel(),
        deliverVerifiedFile: (_, __) async => fail('Cancelled package was delivered.'),
      ),
      throwsA(isA<ApkDownloadCancelled>()),
    );
    expect(requested, 1);
    expect(await dir.list().isEmpty, isTrue);
  });
  for (final action in ApkAction.values) {
    test('$action receives only hash-verified APK bytes', () async {
      final dir = await Directory.systemTemp.createTemp('verified-apk-test');
      final bytes = [80, 75, 3, 4, 1, 2, 3];
      var delivered = 0;
      final progress = <double>[];
      try {
        await downloadAndInstallApk(
          'https://release.example/app.apk',
          expectedSha256: sha256.convert(bytes).toString(),
          action: action,
          temporaryDirectory: () async => dir,
          clientFactory: () =>
              MockClient((_) async => http.Response.bytes(bytes, 200, headers: {
                'content-length': bytes.length.toString(),
              })),
          onProgress: progress.add,
          deliverVerifiedFile: (path, actual) async {
            delivered++;
            expect(actual, action);
            expect(await File(path).readAsBytes(), bytes);
          },
        );
        expect(delivered, 1);
        expect(progress, [0.99, 1.0]);
      } finally {
        await dir.delete(recursive: true);
      }
    });
    test('$action cannot export or install after hash mismatch', () async {
      final dir = await Directory.systemTemp.createTemp('invalid-apk-test');
      var delivered = 0;
      try {
        await expectLater(
          downloadAndInstallApk(
            'https://release.example/app.apk',
            expectedSha256: '0' * 64,
            action: action,
            temporaryDirectory: () async => dir,
            clientFactory: () =>
                MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
            deliverVerifiedFile: (_, __) async {
              delivered++;
            },
          ),
          throwsStateError,
        );
        expect(delivered, 0);
        expect(await dir.list().isEmpty, isTrue);
      } finally {
        await dir.delete(recursive: true);
      }
    });
  }

  test('V14 hash mismatch retries once from zero and then succeeds', () async {
    final dir = await Directory.systemTemp.createTemp('hash-retry-test');
    addTearDown(() => dir.delete(recursive: true));
    final bytes = [80, 75, 9, 9, 9];
    var requested = 0;
    var delivered = 0;
    await downloadAndInstallApk(
      'https://release.example/app.apk',
      expectedSha256: sha256.convert(bytes).toString(),
      temporaryDirectory: () async => dir,
      clientFactory: () => MockClient((_) async {
        requested++;
        // First download is corrupt; the retry is intact.
        return http.Response.bytes(
          requested == 1 ? [1, 2, 3] : bytes,
          200,
          headers: {
            'content-length': '${requested == 1 ? 3 : bytes.length}',
          },
        );
      }),
      deliverVerifiedFile: (_, __) async => delivered++,
    );
    expect(requested, 2);
    expect(delivered, 1);
  });

  test('V14 interrupted partial resumes with Range in a later session',
      () async {
    final dir = await Directory.systemTemp.createTemp('resume-apk-test');
    addTearDown(() => dir.delete(recursive: true));
    final bytes = List<int>.generate(10, (i) => i + 1);
    final digest = sha256.convert(bytes).toString();
    // Seed a partial file as a previous interrupted session left it.
    await File('${dir.path}/NCA-update-${digest.substring(0, 16)}.apk')
        .writeAsBytes(bytes.sublist(0, 4));
    String? range;
    var delivered = 0;
    await downloadAndInstallApk(
      'https://release.example/app.apk',
      expectedSha256: digest,
      temporaryDirectory: () async => dir,
      clientFactory: () => MockClient((request) async {
        range = request.headers['Range'];
        return http.Response.bytes(
          bytes.sublist(4),
          206,
          headers: {'content-range': 'bytes 4-9/10'},
        );
      }),
      deliverVerifiedFile: (path, _) async {
        delivered++;
        expect(await File(path).readAsBytes(), bytes);
      },
    );
    expect(range, 'bytes=4-');
    expect(delivered, 1);
  });
}
