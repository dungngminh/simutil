import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_adb/simutil_adb.dart';
import 'package:simutil_app/src/stream/device_keyboard.dart';
import 'package:simutil_core/simutil_core.dart';

class _Scrcpy implements ScrcpySession {
  final sent = <Object>[];

  @override
  void typeText(String text) => sent.add(text);

  @override
  void pressKey(int keycode, {int metaState = 0}) => sent.add(keycode);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Emulator implements EmulatorGrpcSession {
  final sent = <String>[];

  @override
  void typeText(String text) => sent.add(text);

  @override
  void pressKey(String key) => sent.add('<$key>');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Clipboard with DeviceClipboard implements DeviceSession {
  final calls = <String>[];

  @override
  Future<void> copy() async => calls.add('copy');

  @override
  Future<void> selectAll() async => calls.add('select all');

  @override
  Future<void> paste(String text) async => calls.add('paste $text');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

KeyEvent _down(LogicalKeyboardKey key, {String? character}) => KeyDownEvent(
  physicalKey: PhysicalKeyboardKey.keyA,
  logicalKey: key,
  character: character,
  timeStamp: Duration.zero,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Android: text as text, special keys as key codes, key-ups ignored', () {
    final s = _Scrcpy();
    expect(
      sendKeyToDevice(s, _down(LogicalKeyboardKey.keyA, character: 'a')),
      isTrue,
    );
    expect(sendKeyToDevice(s, _down(LogicalKeyboardKey.backspace)), isTrue);
    // macOS reports arrows with an AppKit function-key character.
    expect(
      sendKeyToDevice(s, _down(LogicalKeyboardKey.arrowLeft, character: '')),
      isTrue,
    );
    expect(
      sendKeyToDevice(
        s,
        const KeyUpEvent(
          physicalKey: PhysicalKeyboardKey.keyA,
          logicalKey: LogicalKeyboardKey.keyA,
          timeStamp: Duration.zero,
        ),
      ),
      isFalse,
    );
    expect(sendKeyToDevice(s, _down(LogicalKeyboardKey.shiftLeft)), isFalse);
    expect(s.sent, ['a', 67, 21]);
  });

  test('Android emulator: text as text, special keys as W3C key values', () {
    final s = _Emulator();
    // Its input types ASCII only: the event stays with the app.
    expect(
      sendKeyToDevice(s, _down(LogicalKeyboardKey.keyE, character: '€')),
      isFalse,
    );
    sendKeyToDevice(s, _down(LogicalKeyboardKey.keyA, character: 'a'));
    sendKeyToDevice(s, _down(LogicalKeyboardKey.enter));
    sendKeyToDevice(s, _down(LogicalKeyboardKey.arrowUp, character: ''));
    expect(s.sent, ['a', '<Enter>', '<ArrowUp>']);
  });

  testWidgets(
    'Cmd+A selects all and Cmd+C copies on the device, Cmd+V pastes the host clipboard',
    (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async =>
            call.method == 'Clipboard.getData' ? {'text': 'host'} : null,
      );
      final s = _Clipboard();

      // No modifier: C is typed, not copied.
      expect(sendKeyToDevice(s, _down(LogicalKeyboardKey.keyC)), isFalse);
      await simulateKeyDownEvent(LogicalKeyboardKey.metaLeft);
      expect(sendKeyToDevice(s, _down(LogicalKeyboardKey.keyA)), isTrue);
      expect(sendKeyToDevice(s, _down(LogicalKeyboardKey.keyC)), isTrue);
      expect(sendKeyToDevice(s, _down(LogicalKeyboardKey.keyV)), isTrue);
      // Other shortcuts stay with the app.
      expect(sendKeyToDevice(s, _down(LogicalKeyboardKey.keyQ)), isFalse);
      await simulateKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();

      expect(s.calls, ['select all', 'copy', 'paste host']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  Future<bool> withKeys(
    DeviceSession s,
    List<LogicalKeyboardKey> held,
    KeyEvent e,
  ) async {
    for (final k in held) {
      await simulateKeyDownEvent(k);
    }
    final sent = sendKeyToDevice(s, e);
    for (final k in held.reversed) {
      await simulateKeyUpEvent(k);
    }
    return sent;
  }

  final at = _down(LogicalKeyboardKey.keyL, character: '@');
  const altGr = [LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.altRight];

  testWidgets('Option characters are typed on macOS, Cmd and Ctrl are not', (
    tester,
  ) async {
    final s = _Scrcpy();
    // Option+L on a German Mac layout.
    expect(await withKeys(s, [LogicalKeyboardKey.altLeft], at), isTrue);
    expect(await withKeys(s, [LogicalKeyboardKey.metaLeft], at), isFalse);
    // Ctrl without Alt is a shortcut (Ctrl+A / C / V are the clipboard's).
    expect(
      await withKeys(s, [
        LogicalKeyboardKey.controlLeft,
      ], _down(LogicalKeyboardKey.keyQ, character: 'q')),
      isFalse,
    );
    // Special keys with Option stay with the app.
    expect(
      await withKeys(s, [
        LogicalKeyboardKey.altLeft,
      ], _down(LogicalKeyboardKey.arrowLeft, character: '')),
      isFalse,
    );
    expect(s.sent, ['@']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'AltGr characters are typed on Windows, a plain Alt is a shortcut',
    (tester) async {
      final s = _Scrcpy();
      // AltGr on Windows arrives as Ctrl+Alt.
      expect(await withKeys(s, altGr, at), isTrue);
      expect(
        await withKeys(s, [
          LogicalKeyboardKey.altLeft,
        ], _down(LogicalKeyboardKey.keyF, character: 'f')),
        isFalse,
      );
      expect(s.sent, ['@']);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('Alt is a shortcut on Linux', (tester) async {
    final s = _Scrcpy();
    expect(
      await withKeys(s, [
        LogicalKeyboardKey.altLeft,
      ], _down(LogicalKeyboardKey.keyF, character: 'f')),
      isFalse,
    );
    expect(s.sent, isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}
