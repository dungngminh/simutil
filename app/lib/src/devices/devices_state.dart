import 'package:equatable/equatable.dart';
import 'package:simutil_core/simutil_core.dart';

/// Device lists shown in the tray and the main window.
final class DevicesState extends Equatable {
  const DevicesState({
    this.androidEmulators = const [],
    this.androidDevices = const [],
    this.iosSimulators = const [],
    this.iosDevices = const [],
    this.harmonySimulators = const [],
    this.harmonyDevices = const [],
    this.loading = false,
    this.slimmed = const {},
    this.busy = const {},
  });

  final List<Device> androidEmulators;
  final List<Device> androidDevices;
  final List<Device> iosSimulators;
  final List<Device> iosDevices;
  final List<Device> harmonySimulators;
  final List<Device> harmonyDevices;

  /// True while a refresh is running.
  final bool loading;

  /// Simulator UDIDs running slim.
  final Set<String> slimmed;

  /// Device ids with a start/stop/slim in progress.
  final Set<String> busy;

  /// Every device, by OS, real devices before emulators / simulators.
  List<Device> get all => [
    ...androidDevices,
    ...androidEmulators,
    ...iosDevices,
    ...iosSimulators,
    ...harmonyDevices,
    ...harmonySimulators,
  ];

  DevicesState copyWith({
    List<Device>? androidEmulators,
    List<Device>? androidDevices,
    List<Device>? iosSimulators,
    List<Device>? iosDevices,
    List<Device>? harmonySimulators,
    List<Device>? harmonyDevices,
    bool? loading,
    Set<String>? slimmed,
    Set<String>? busy,
  }) => DevicesState(
    androidEmulators: androidEmulators ?? this.androidEmulators,
    androidDevices: androidDevices ?? this.androidDevices,
    iosSimulators: iosSimulators ?? this.iosSimulators,
    iosDevices: iosDevices ?? this.iosDevices,
    harmonySimulators: harmonySimulators ?? this.harmonySimulators,
    harmonyDevices: harmonyDevices ?? this.harmonyDevices,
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
    _keys(harmonySimulators),
    _keys(harmonyDevices),
    loading,
    slimmed,
    busy,
  ];

  static List<String> _keys(List<Device> devices) => [
    for (final d in devices) '${d.id}|${d.name}|${d.state.name}',
  ];
}
