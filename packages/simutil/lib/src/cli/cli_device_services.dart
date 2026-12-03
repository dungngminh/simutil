import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:simutil_adb/simutil_adb.dart';
import 'package:simutil_apple/simutil_apple.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_harmony/simutil_harmony.dart';

/// Headless device services for CLI commands.
class CliDeviceServices {
  /// Creates services keyed by [DeviceOs].
  ///
  /// Defaults to adb, simctl and hdc services backed by a synchronous
  /// `CommandExec()`; pass [services] to inject fakes in tests.
  CliDeviceServices({Map<DeviceOs, DeviceService>? services})
    : _services = services ?? _defaultServices(CommandExec());

  final Map<DeviceOs, DeviceService> _services;

  static Map<DeviceOs, DeviceService> _defaultServices(CommandExec exec) => {
    DeviceOs.android: AndroidDeviceService(exec),
    DeviceOs.ios: IOSDeviceService(exec),
    DeviceOs.harmony: HarmonyDeviceService(exec),
  };

  /// The HarmonyOS service backing the `harmony` subcommands.
  HarmonyDeviceService get harmonyService {
    final service = _services[DeviceOs.harmony];
    if (service is HarmonyDeviceService) return service;
    cliUsage('No HarmonyOS service registered');
  }

  /// Lists devices with optional platform/type/state filters.
  Future<List<Device>> listDevices({
    bool android = true,
    bool ios = true,
    bool harmony = true,
    bool emulator = true,
    bool physical = true,
    bool runningOnly = false,
  }) async {
    final devices = <Device>[];
    for (final MapEntry(key: os, value: service) in _services.entries) {
      final include = switch (os) {
        DeviceOs.android => android,
        // iOS tooling only exists on macOS.
        DeviceOs.ios => ios && Platform.isMacOS,
        DeviceOs.harmony => harmony,
      };
      if (!include) continue;
      if (emulator) devices.addAll(await service.getSimulators());
      if (physical) devices.addAll(await service.getPhysicalDevices());
    }
    if (runningOnly) {
      return devices.where((d) => d.isRunning).toList();
    }
    return devices;
  }

  /// Resolves [id] to a single [Device], using [osHint] when ids collide.
  ///
  /// A running Android emulator's id is its serial (`emulator-5554`); it
  /// also matches its AVD name, the id it had before it was launched. An id
  /// match wins, so an AVD named like another emulator's serial does not
  /// make the serial ambiguous. [osHint] narrows the devices before either
  /// match.
  Future<Device> resolveDevice(String id, {DeviceOs? osHint}) async {
    final all = await listDevices();
    final devices = osHint == null
        ? all
        : all.where((d) => d.os == osHint).toList();
    final byId = devices.where((d) => d.id == id).toList();
    final matches = byId.isNotEmpty
        ? byId
        : devices.where((d) => _matchesSimulatorName(d, id)).toList();
    if (matches.isEmpty) {
      if (osHint != null && all.any((d) => d.id == id)) {
        cliUsage('No ${osHint.name} device with id "$id"');
      }
      cliUsage('Device not found: $id');
    }
    if (osHint != null) return matches.first;
    if (matches.length > 1) {
      cliUsage(
        'Ambiguous device id "$id". Use -a/--android, -i/--ios or '
        '--harmony.',
      );
    }
    return matches.first;
  }

  /// Launches [device], optionally with Android cold boot / no-audio flags
  /// and [cameraArgs] (from `emulatorCameraArgs`), or [headless] (no
  /// emulator window / Simulator app).
  Future<void> launchDevice(
    Device device, {
    bool cold = false,
    bool noAudio = false,
    bool headless = false,
    List<String> cameraArgs = const [],
  }) async {
    final android = device.os == DeviceOs.android;
    final extra = <String>[];
    // These are Android emulator flags; other launchers reject them.
    if (android) {
      if (cold) extra.add('-no-snapshot-load');
      if (noAudio) extra.add('-no-audio');
      extra.addAll(cameraArgs);
    }

    await _serviceFor(device).launchDevice(
      deviceId: device.id,
      additionalArgs: extra,
      headless: headless,
    );
  }

  /// An emulator's name is also a device id before it starts; a running
  /// Android emulator's serial is different from its AVD name.
  static bool _matchesSimulatorName(Device device, String name) =>
      device.type == DeviceType.simulator &&
      device.os != DeviceOs.ios &&
      device.name == name;

  /// Shuts down [device] when it is a simulator/emulator.
  Future<bool> shutdownDevice(Device device) =>
      _serviceFor(device).shutdownSimulator(deviceId: device.id);

  /// Erases a shut-down simulator/emulator's user data.
  Future<bool> wipeDevice(Device device) =>
      _serviceFor(device).wipeData(deviceId: device.id);

  /// Permanently deletes a shut-down simulator/emulator.
  Future<bool> deleteDevice(Device device) =>
      _serviceFor(device).deleteSimulator(deviceId: device.id);

  DeviceService _serviceFor(Device device) =>
      _services[device.os] ??
      cliUsage('No service registered for ${device.os.name}');
}

/// Throws [UsageException] for invalid CLI input outside a [Command].
Never cliUsage(String message) => throw UsageException(message, '');

/// Parses `-a`/`-i`/`--harmony` flags into an optional [DeviceOs] hint.
DeviceOs? osHintFromFlags(ArgResults results) {
  final android = results['android'] == true;
  final ios = results['ios'] == true;
  final harmony = results['harmony'] == true;
  final chosen = [android, ios, harmony].where((v) => v).length;
  if (chosen > 1) {
    cliUsage('Use only one of -a/--android, -i/--ios or --harmony.');
  }
  if (android) return DeviceOs.android;
  if (ios) return DeviceOs.ios;
  if (harmony) return DeviceOs.harmony;
  return null;
}
