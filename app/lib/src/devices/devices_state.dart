import 'package:equatable/equatable.dart';
import 'package:simutil_core/simutil_core.dart';

/// Device lists shown in the tray and the main window.
final class DevicesState extends Equatable {
  const DevicesState({
    this.androidEmulators = const [],
    this.androidDevices = const [],
    this.iosSimulators = const [],
    this.iosDevices = const [],
    this.loading = false,
    this.slimmed = const {},
    this.busy = const {},
  });

  final List<Device> androidEmulators;
  final List<Device> androidDevices;
  final List<Device> iosSimulators;
  final List<Device> iosDevices;

  /// True while a refresh is running.
  final bool loading;

  /// Simulator UDIDs running slim.
  final Set<String> slimmed;

  /// [busyKey]s of the devices with a start/stop/slim in progress.
  final Set<String> busy;

  /// Whether [device] has a start/stop/slim in progress.
  bool isBusy(Device device) => busy.contains(busyKey(device));

  /// How [device] is kept in [busy]: its id, but an Android emulator by
  /// its AVD name, because it lists under the AVD name while off and under
  /// its serial (`emulator-5554`) once it runs.
  static String busyKey(Device device) =>
      device.os == DeviceOs.android && device.type.isSimulator
      ? device.name
      : device.id;

  /// Every device, by OS, real devices before emulators / simulators.
  List<Device> get all => [
    ...androidDevices,
    ...androidEmulators,
    ...iosDevices,
    ...iosSimulators,
  ];

  DevicesState copyWith({
    List<Device>? androidEmulators,
    List<Device>? androidDevices,
    List<Device>? iosSimulators,
    List<Device>? iosDevices,
    bool? loading,
    Set<String>? slimmed,
    Set<String>? busy,
  }) => DevicesState(
    androidEmulators: androidEmulators ?? this.androidEmulators,
    androidDevices: androidDevices ?? this.androidDevices,
    iosSimulators: iosSimulators ?? this.iosSimulators,
    iosDevices: iosDevices ?? this.iosDevices,
    loading: loading ?? this.loading,
    slimmed: slimmed ?? this.slimmed,
    busy: busy ?? this.busy,
  );

  @override
  List<Object?> get props => [
    _keys(androidEmulators),
    _keys(androidDevices),
    _keys(iosSimulators),
    _keys(iosDevices),
    loading,
    slimmed,
    busy,
  ];

  static List<String> _keys(List<Device> devices) => [
    for (final d in devices) '${d.id}|${d.name}|${d.state.name}',
  ];
}
