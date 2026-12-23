// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:football_viewer/widgets/resilient_logo.dart';

void main() {
  testWidgets('logo decodes by width only so aspect ratio is never stretched',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: ResilientLogo(
            value: 'https://example.com/wide-logo.png',
            width: 160,
            height: 100,
            fallback: Text('fallback'),
          ),
        ),
      ),
    );
    final image = tester.widget<Image>(find.byType(Image));
    expect(image.fit, BoxFit.contain);
    expect(image.width, 160);
    expect(image.height, 100);
    // Decode height must stay null: width+height decode forces exact-size
    // resize and distorts non-square logos.
    final provider = image.image;
    expect(provider, isA<ResizeImage>());
    final resize = provider as ResizeImage;
    expect(resize.height, isNull);
    expect(resize.width, isNotNull);
  });
}
