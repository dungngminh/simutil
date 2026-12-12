import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_app/src/stream/ios/frame_pack.dart';

void main() {
  // Trimmed from a real NewFrames.json.
  const json = {
    '374': {
      'name': 'Watch Series 11 42',
      'colors': 'yes',
      'x': '37',
      'y': '165',
      'mask': 'yes',
    },
    '410': {'name': 'Watch Ultra 2024', 'colors': 'yes', 'x': '62', 'y': '214'},
    '1206': {'name': 'iPhone 17 Portrait', 'x': '53', 'y': '43'},
    '2853': {
      'overlap': {
        '2007': {
          'name': 'iPhone Duo Inner Landscape',
          'x': '62',
          'y': '70',
          'mask': 'yes',
          'colors': 'yes',
          'resizeWidth': '2853',
          'resizeHeight': '2007',
        },
      },
    },
    'variants': {
      'Watch Series 10 42': {
        'name': 'Watch Series 10 42',
        'mask': 'yes',
        'x': '36',
        'y': '159',
      },
    },
  };
  const files = [
    'Watch Series 11 42 Aluminum Silver + Sport Band Neon Yellow.webp',
    'Watch Series 11 42 Titanium Slate + Milanese Loop.webp',
    'Watch Series 11 42_mask.webp',
    'Watch Series 10 42.webp',
    'Watch Series 10 42_mask.webp',
    'Watch Ultra 2024 Black + Trail Loop Blue.webp',
    'iPhone 17 Portrait White.webp',
    'iPhone Duo Inner Landscape Night Sky.webp',
    'iPhone Duo Inner Landscape Star White.webp',
    'iPhone Duo Inner Landscape_mask.webp',
  ];
  final pack = FramePack.parse('/frames', json, files);

  test('matches a watch by screen size, with colours and mask', () {
    final f = pack.match(
      width: 374,
      height: 446,
      deviceName: 'Apple Watch Series 11 (42mm)',
    )!;
    expect(f.name, 'Watch Series 11 42');
    expect(f.screen, const Rect.fromLTWH(37, 165, 374, 446));
    expect(f.colors, [
      'Aluminum Silver + Sport Band Neon Yellow',
      'Titanium Slate + Milanese Loop',
    ]);
    expect(f.hasMask, isTrue);
    expect(
      pack.imagePath(f, 'Titanium Slate + Milanese Loop'),
      '/frames/Watch Series 11 42 Titanium Slate + Milanese Loop.webp',
    );
    expect(
      pack.imagePath(f, 'gone'),
      '/frames/Watch Series 11 42 Aluminum Silver + Sport Band Neon Yellow.webp',
    );
  });

  test('prefers the variant named after the model', () {
    final f = pack.match(
      width: 374,
      height: 446,
      deviceName: 'Apple Watch Series 10 (42mm)',
    )!;
    expect(f.name, 'Watch Series 10 42');
    expect(f.screen.topLeft, const Offset(36, 159));
    expect(f.colors, isEmpty);
    expect(pack.imagePath(f), '/frames/Watch Series 10 42.webp');
  });

  test('leaves the iPhone Duo to its 3D view', () {
    expect(
      pack.match(width: 2853, height: 2007, deviceName: 'iPhone Duo'),
      isNull,
    );
  });

  test('leaves phones to Xcode frames', () {
    expect(
      pack.match(width: 1206, height: 2622, deviceName: 'iPhone 17'),
      isNull,
    );
  });

  test('loads the bundled pack from the app assets', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final bundled = await FramePack.loadBundled(rootBundle);
    final f = bundled.match(
      width: 410,
      height: 502,
      deviceName: 'Apple Watch Ultra 2 (49mm)',
    )!;
    expect(f.name, 'Watch Ultra 2024');
    expect(f.colors, isNotEmpty);
    expect(
      (await rootBundle.load(bundled.imagePath(f))).lengthInBytes,
      greaterThan(0),
    );
  });
}
