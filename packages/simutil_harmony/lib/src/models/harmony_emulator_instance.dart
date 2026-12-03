import 'dart:convert';

import 'package:simutil_core/simutil_core.dart';

/// One instance from `Emulator -list [-details]`.
class HarmonyEmulatorInstance {
  /// Creates an instance description.
  const HarmonyEmulatorInstance({
    required this.name,
    required this.deviceType,
    required this.osVersion,
    required this.apiVersion,
    required this.instancePath,
    required this.imageRoot,
    required this.isRunning,
    this.screenWidth,
    this.screenHeight,
  });

  /// Parses one JSON object of the `Emulator -list -details` array.
  factory HarmonyEmulatorInstance.fromJson(Map<String, dynamic> json) {
    String text(String key) => json[key]?.toString() ?? '';
    int? integer(String key) => int.tryParse(text(key));
    return HarmonyEmulatorInstance(
      name: text('name'),
      deviceType: text('deviceType'),
      osVersion: text('os.osVersion'),
      apiVersion: text('os.apiVersion'),
      instancePath: text('instancePath'),
      imageRoot: text('imageRoot'),
      isRunning: text('isRunning') == 'true',
      screenWidth:
          integer('hw.lcd.single.width') ?? integer('hw.lcd.double.width'),
      screenHeight:
          integer('hw.lcd.single.height') ?? integer('hw.lcd.double.height'),
    );
  }

  /// Instance name (`Mate 90 Pro`); also its device id.
  final String name;

  /// `phone`, `foldable`, `tablet`, `2in1`, `wearable`, `tv`, `car`…
  final String deviceType;

  /// `HarmonyOS 7.0.0(26.0.1)`.
  final String osVersion;

  /// `26.0.1`.
  final String apiVersion;

  /// Absolute instance directory (`~/.Huawei/Emulator/deployed/<name>`).
  final String instancePath;

  /// Directory holding downloaded system images.
  final String imageRoot;

  /// Whether the emulator process is running.
  final bool isRunning;

  /// Screen width in pixels when the instance config knows it.
  final int? screenWidth;

  /// Screen height in pixels when the instance config knows it.
  final int? screenHeight;

  /// [Device] for UIs: [state] defaults to booted/shutdown from [isRunning].
  Device toDevice({DeviceState? state}) => Device.harmony(
    id: name,
    name: name,
    platform: osVersion.isEmpty ? 'HarmonyOS' : osVersion,
    type: DeviceType.simulator,
    state: state ?? (isRunning ? DeviceState.booted : DeviceState.shutdown),
  );

  /// Parses the JSON array printed by `Emulator -list -details`.
  ///
  /// Non-JSON output (for example a licence or config error) yields an empty
  /// list so callers can show their own empty state.
  static List<HarmonyEmulatorInstance> parseList(String output) {
    final start = output.indexOf('[');
    final end = output.lastIndexOf(']');
    if (start < 0 || end <= start) return const [];
    try {
      final decoded = jsonDecode(output.substring(start, end + 1));
      if (decoded is! List) return const [];
      return [
        for (final entry in decoded)
          if (entry is Map<String, dynamic>)
            HarmonyEmulatorInstance.fromJson(entry),
      ].where((instance) => instance.name.isNotEmpty).toList();
    } on FormatException {
      return const [];
    }
  }
}
