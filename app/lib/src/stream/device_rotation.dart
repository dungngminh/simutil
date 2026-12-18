import 'package:flutter/foundation.dart';
import 'package:simutil_adb/simutil_adb.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_core/simutil_core.dart';

/// A quarter turn of the device, as Simulator's Device > Rotate Left / Right.
enum RotateDirection { left, right }

/// Whether [rotateDevice] can turn [session]'s device: a USB iPhone / iPad
/// is view only.
bool canRotate(DeviceSession session) =>
    session is IosSimSession ||
    session is EmulatorGrpcSession ||
    session is ScrcpySession;

/// Whether [session]'s device can turn [direction] from where it is now:
/// an iPhone Duo has no upside down, so it stops at either landscape
/// (a quarter turn of 1 is landscape right, 3 landscape left).
bool canRotateTo(DeviceSession session, RotateDirection direction) =>
    canRotate(session) &&
    switch (session) {
      IosSimSession(isDuo: true, :final quarterTurns) =>
        quarterTurns.value != (direction == RotateDirection.right ? 1 : 3),
      _ => true,
    };

/// Turns [session]'s device a quarter turn [direction]; the stream follows.
/// Throws [StateError] when the device refuses.
Future<void> rotateDevice(
  DeviceSession session,
  RotateDirection direction, {
  required CommandExec exec,
  required String adbPath,
}) => switch (session) {
  IosSimSession() => session.rotate(direction),
  EmulatorGrpcSession() || ScrcpySession() => rotateAndroid(
    exec,
    adbPath,
    session.deviceId,
    direction,
    emulator: session is EmulatorGrpcSession,
  ),
  _ => throw StateError('This device cannot be rotated from SimUtil'),
};

/// An emulator streamed over gRPC turns its own skin (`adb emu rotate`, a
/// quarter turn clockwise), which the stream follows; a device streamed by
/// scrcpy gets auto-rotate turned off and its locked rotation stepped.
@visibleForTesting
Future<void> rotateAndroid(
  CommandExec exec,
  String adbPath,
  String serial,
  RotateDirection direction, {
  required bool emulator,
}) async {
  Future<CommandResult> adb(List<String> args) => exec.run(
    adbPath,
    arguments: ['-s', serial, ...args],
    timeout: const Duration(seconds: 15),
    priority: CommandPriority.interactive,
  );
  if (emulator) {
    // ponytail: the console only turns clockwise, so left is three turns;
    // the gRPC physical-model RPC could do it in one if the proto grows it.
    for (var i = 0; i < (direction == RotateDirection.right ? 1 : 3); i++) {
      final result = await adb(['emu', 'rotate']);
      // `adb emu` exits 0 even when the console says KO.
      if (!result.success || result.stdout.contains('KO')) {
        throw StateError('Rotate failed: ${result.stdout.trim()}');
      }
    }
    return;
  }
  // user_rotation counts quarter turns counterclockwise (ROTATION_90 is the
  // device turned left). ponytail: steps from the last locked rotation, so
  // the first turn after auto-rotate had turned the device may jump.
  final step = direction == RotateDirection.left ? 1 : 3;
  final result = await adb([
    'shell',
    'settings put system accelerometer_rotation 0 && '
        'settings put system user_rotation '
        r'$(( ($(settings get system user_rotation) + '
        '$step) % 4 ))',
  ]);
  if (!result.success) throw StateError(result.stderr.trim());
}
