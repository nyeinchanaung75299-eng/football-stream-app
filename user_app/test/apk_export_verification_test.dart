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
}
