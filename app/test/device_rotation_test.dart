import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_app/src/stream/device_rotation.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_core/testing.dart';

List<List<String>> _commands(FakeCommandExec exec) => [
  for (final c in exec.calls) [c.command, ...c.arguments],
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an iOS simulator turns through devicectl', () async {
    final exec = FakeCommandExec((_, _) => FakeCommandExec.ok());
    await rotateDevice(
      IosSimSession('SIM-1', exec: exec),
      RotateDirection.left,
      exec: exec,
      adbPath: 'adb',
    );
    expect(_commands(exec), [
      [
        'xcrun', 'devicectl', 'device', 'orientation', 'rotate', 'left', //
        '-d', 'SIM-1', '-q',
      ],
    ]);
  });

  test('an iPhone Duo stops at either landscape', () {
    final duo = IosSimSession(
      'SIM-1',
      exec: FakeCommandExec((_, _) => FakeCommandExec.ok()),
    )..isDuo = true;
    bool can(RotateDirection d) => canRotateTo(duo, d);
    expect(
      [can(RotateDirection.left), can(RotateDirection.right)],
      [true, true],
    );
    duo.quarterTurns.value = 1; // landscape right
    expect(
      [can(RotateDirection.left), can(RotateDirection.right)],
      [true, false],
    );
    duo.quarterTurns.value = 3; // landscape left
    expect(
      [can(RotateDirection.left), can(RotateDirection.right)],
      [false, true],
    );
  });

  test('a devicectl failure surfaces', () {
    final exec = FakeCommandExec((_, _) => FakeCommandExec.fail('no device'));
    expect(
      IosSimSession('SIM-1', exec: exec).rotate(RotateDirection.right),
      throwsA(isA<StateError>()),
    );
  });

  test(
    'an emulator turns clockwise once for right, three times for left',
    () async {
      for (final (direction, turns) in [
        (RotateDirection.right, 1),
        (RotateDirection.left, 3),
      ]) {
        final exec = FakeCommandExec((_, _) => FakeCommandExec.ok('OK'));
        await rotateAndroid(
          exec,
          'adb',
          'emulator-5554',
          direction,
          emulator: true,
        );
        expect(_commands(exec), [
          for (var i = 0; i < turns; i++)
            ['adb', '-s', 'emulator-5554', 'emu', 'rotate'],
        ]);
      }
    },
  );

  test('an emulator console KO is a failure', () {
    final exec = FakeCommandExec((_, _) => FakeCommandExec.ok('KO: nope'));
    expect(
      rotateAndroid(
        exec,
        'adb',
        'emulator-5554',
        RotateDirection.right,
        emulator: true,
      ),
      throwsA(isA<StateError>()),
    );
  });

  test('a device locks auto-rotate and steps user_rotation', () async {
    for (final (direction, step) in [
      (RotateDirection.left, 1),
      (RotateDirection.right, 3),
    ]) {
      final exec = FakeCommandExec((_, _) => FakeCommandExec.ok());
      await rotateAndroid(exec, 'adb', 'R5CT', direction, emulator: false);
      expect(_commands(exec), [
        [
          'adb', '-s', 'R5CT', 'shell', //
          'settings put system accelerometer_rotation 0 && '
              'settings put system user_rotation '
              r'$(( ($(settings get system user_rotation) + '
              '$step) % 4 ))',
        ],
      ]);
    }
  });
}
