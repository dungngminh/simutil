import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:simutil_app/src/stream/ios/apple_chrome.dart';
import 'package:simutil_app/src/stream/ios/iphone_bezels.dart';
import 'package:simutil_app/src/ui/shared/apple_device_frame.dart';
import 'package:simutil_core/simutil_core.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late IphoneBezels bezels;
  setUpAll(() async => bezels = await IphoneBezels.loadBundled(rootBundle));

  test('matches a simulator to its body, colours and screen hole', () async {
    final b = bezels.match('iPhone 17 Pro')!;
    expect(b.body, 'iPhone 17 Pro Portrait');
    expect(b.colors, ['Cosmic Orange', 'Deep Blue', 'Silver']);
    expect(b.screen.size, const Size(1206, 2622));
    expect(
      b.imagePath('Silver'),
      'assets/bezels/iPhone 17 Pro Portrait Silver.webp',
    );
    // Every colour's image is bundled.
    for (final c in b.colors) {
      expect((await rootBundle.load(b.imagePath(c))).lengthInBytes, isNonZero);
    }
  });

  test('picks a dark colour when none is chosen', () {
    expect(bezels.match('iPhone 16')!.colorFor(null), 'Black');
    expect(bezels.match('iPhone 16')!.colorFor('Teal'), 'Teal');
  });

  test('maps models that share a front', () {
    expect(bezels.match('iPhone 13 mini')!.body, 'iPhone 12-13 mini Portrait');
    expect(bezels.match('iPhone 13')!.body, 'iPhone 12-13 Pro Portrait');
    expect(
      bezels.match('iPhone SE (3rd generation)')!.body,
      'iPhone 8 and 2020 SE',
    );
    expect(bezels.match('iPhone SE (3rd generation)')!.colors, isEmpty);
  });

  test('leaves models without art to Xcode', () {
    expect(bezels.match('iPhone 16e'), isNull);
    expect(bezels.match('iPhone Duo'), isNull);
    expect(bezels.match('iPad Air 11-inch (M3)'), isNull);
  });

  test('finds the side buttons painted on every bezel', () {
    final b = bezels.match('iPhone 17 Pro')!;
    expect(b.buttons.keys, [
      DeviceButton.lock,
      DeviceButton.volumeDown,
      DeviceButton.volumeUp,
    ]);
    // Volume on the left, up above down; the side button on the right.
    expect(b.buttons[DeviceButton.volumeUp]!.left, 0);
    expect(
      b.buttons[DeviceButton.volumeUp]!.top,
      lessThan(b.buttons[DeviceButton.volumeDown]!.top),
    );
    expect(b.buttons[DeviceButton.lock]!.right, closeTo(1, 0.001));
  });

  testWidgets('clicking a painted button presses it', (tester) async {
    final b = bezels.match('iPhone 17 Pro')!;
    final pressed = <DeviceButton>[];
    await tester.binding.setSurfaceSize(const Size(500, 1000));
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: AppleDeviceFrame(
            chrome: const AppleChrome(
              body: Size(440, 912),
              screen: Size(402, 874),
            ),
            maxHeight: 1000,
            bezel: b,
            onButton: pressed.add,
            child: const SizedBox.expand(),
          ),
        ),
      ),
    );
    final box = tester.getRect(find.byType(FittedBox));
    for (final button in b.buttons.keys) {
      final r = b.buttons[button]!;
      await tester.tapAt(
        box.topLeft +
            Offset(
              (r.left + r.width / 2) * box.width,
              (r.top + r.height / 2) * box.height,
            ),
      );
    }
    expect(pressed, b.buttons.keys.toList());
  });
}
