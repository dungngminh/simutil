import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:simutil/simutil.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_core/testing.dart';
import 'package:test/test.dart';

void main() {
  final emulator = testAndroidEmulator();
  final phone = testAndroidPhone(state: DeviceState.shutdown);

  late FakeDeviceService android;
  late CliDeviceServices services;

  setUp(() {
    android = FakeDeviceService(simulators: [emulator], physical: [phone]);
    services = CliDeviceServices(services: {DeviceOs.android: android});
  });

  test('listDevices applies type and running filters', () async {
    expect(await services.listDevices(), [emulator, phone]);
    expect(await services.listDevices(physical: false), [emulator]);
    expect(await services.listDevices(runningOnly: true), [emulator]);
    expect(await services.listDevices(android: false), isEmpty);
  });

  test('listDevices reports a list that fails and lists the rest', () async {
    final warnings = StringBuffer();
    final ios = FakeDeviceService(
      listError: const DeviceListException('simctl list exited with 1'),
    );
    services = CliDeviceServices(
      services: {DeviceOs.android: android, DeviceOs.ios: ios},
      warnings: warnings,
    );

    expect(await services.listDevices(), [emulator, phone]);
    if (Platform.isMacOS) {
      expect(
        warnings.toString(),
        'Warning: could not list devices: simctl list exited with 1\n'
        'Warning: could not list devices: simctl list exited with 1\n',
      );
    }
  });

  test('listDevices warns about a failed list on every platform', () async {
    final warnings = StringBuffer();
    android.listError = const DeviceListException('adb devices exited with 1');
    services = CliDeviceServices(
      services: {DeviceOs.android: android},
      warnings: warnings,
    );

    expect(await services.listDevices(), isEmpty);
    expect(
      warnings.toString(),
      'Warning: could not list devices: adb devices exited with 1\n'
      'Warning: could not list devices: adb devices exited with 1\n',
    );
  });

  test('launchDevice routes to the device OS service with flags', () async {
    await services.launchDevice(emulator, cold: true, noAudio: true);
    final launch = android.launched.single;
    expect(launch.deviceId, emulator.id);
    expect(launch.args, ['-no-snapshot-load', '-no-audio']);
  });

  test('launchDevice appends camera args for Android', () async {
    await services.launchDevice(
      emulator,
      cameraArgs: ['-camera-back', 'webcam0'],
    );
    expect(android.launched.single.args, ['-camera-back', 'webcam0']);
  });

  test('shutdownDevice routes to the device OS service', () async {
    expect(await services.shutdownDevice(emulator), isTrue);
    expect(android.shutdown, [emulator.id]);
  });

  test('resolveDevice finds a running emulator by its AVD name', () async {
    final running = testAndroidEmulator(name: 'Pixel_7');
    services = CliDeviceServices(
      services: {
        DeviceOs.android: FakeDeviceService(simulators: [running]),
      },
    );

    expect(await services.resolveDevice('Pixel_7'), running);
    expect(await services.resolveDevice('emulator-5554'), running);
  });

  test('resolveDevice prefers an id over an AVD of that name', () async {
    final running = testAndroidEmulator(name: 'Pixel_7');
    // An AVD that is (oddly) named like the running emulator's serial.
    final namesake = testAndroidEmulator(
      id: 'emulator-5554-avd',
      name: 'emulator-5554',
      state: DeviceState.shutdown,
    );
    services = CliDeviceServices(
      services: {
        DeviceOs.android: FakeDeviceService(simulators: [running, namesake]),
      },
    );

    expect(await services.resolveDevice('emulator-5554'), running);
  });

  test('resolveDevice applies the OS hint before matching', () async {
    final avd = testAndroidEmulator(
      id: 'Shared',
      name: 'Shared',
      state: DeviceState.shutdown,
    );
    final sim = testIosSimulator(id: 'Pixel_7');
    final running = testAndroidEmulator(name: 'Pixel_7');
    services = CliDeviceServices(
      services: {
        DeviceOs.android: FakeDeviceService(simulators: [avd, running]),
        DeviceOs.ios: FakeDeviceService(simulators: [sim]),
      },
    );

    // An iOS id match must not hide the Android AVD of that name.
    expect(
      await services.resolveDevice('Pixel_7', osHint: DeviceOs.android),
      running,
    );
    // iOS devices are only listed on macOS.
    if (Platform.isMacOS) {
      expect(
        await services.resolveDevice('Pixel_7', osHint: DeviceOs.ios),
        sim,
      );
    }
  });

  test('resolveDevice does not match a physical device by name', () {
    expect(services.resolveDevice(phone.name), throwsA(isA<UsageException>()));
  });

  test('resolveDevice throws UsageException for unknown id', () {
    expect(services.resolveDevice('nope'), throwsA(isA<UsageException>()));
  });
}
