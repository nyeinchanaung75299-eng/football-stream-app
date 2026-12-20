import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/screens/ios_player_page.dart';

void main() {
  test('CENC key decoding accepts hex, base64 and base64url (V20)', () {
    final bytes = List<int>.generate(16, (i) => i);
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    expect(decodeIosCencKey(hex), hex);
    expect(decodeIosCencKey(hex.toUpperCase()), hex);
    expect(decodeIosCencKey(base64Encode(bytes)), hex);
    expect(decodeIosCencKey(base64UrlEncode(bytes).replaceAll('=', '')), hex);
    expect(decodeIosCencKey('not-a-key'), '');
    expect(decodeIosCencKey(''), '');
    expect(decodeIosCencKey(null), '');
  });
}
