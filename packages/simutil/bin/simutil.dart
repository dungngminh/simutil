import 'dart:io';

import 'package:simutil/simutil.dart';

Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty) return runSimutilTui();
  await runSimutilCli(arguments);
  // On Windows a launched emulator stays a child of this process (see
  // `AndroidDeviceService.emulatorStartMode`), and Dart would wait for it
  // to exit before returning to the shell.
  await Future.wait([stdout.flush(), stderr.flush()]);
  exit(exitCode);
}
