import 'package:bloc_signals/bloc_signals.dart';
import 'package:equatable/equatable.dart';
import 'package:simutil_app/src/devices/devices_cubit.dart';
import 'package:simutil_app/src/settings/desktop_settings_store.dart';
import 'package:simutil_app/src/stream/streams_cubit.dart';
import 'package:simutil_core/simutil_core.dart';

/// Slim mode: whether streamed and newly started simulators run slim, and
/// whether a switch is being applied.
final class SlimModeState extends Equatable {
  const SlimModeState({this.enabled = false, this.applying = false});

  /// Simulators run without background services (else: default).
  final bool enabled;

  /// Open simulators are rebooting into the new mode.
  final bool applying;

  @override
  List<Object?> get props => [enabled, applying];
}

/// The one path that changes a simulator's slim state: it closes the
/// stream, reboots the simulator through [DevicesCubit.setSlim] and reopens
/// the stream, so tiles never keep a session of the old boot. The mode is
/// restored from and saved to [store] when given.
class SlimModeCubit extends CubitSignal<SlimModeState> {
  SlimModeCubit({
    required DevicesCubit devices,
    required StreamsCubit streams,
    DesktopSettingsStore? store,
  }) : _devices = devices,
       _streams = streams,
       _store = store,
       super(
         initialState: SlimModeState(
           enabled: readField<bool>(store?.section(_key), 'enabled') ?? false,
         ),
       );

  static const _key = 'slim';
  final DevicesCubit _devices;
  final StreamsCubit _streams;
  final DesktopSettingsStore? _store;

  @override
  void onChange(Change<SlimModeState> change) {
    super.onChange(change);
    if (change.currentState.enabled == change.nextState.enabled) return;
    _store?.write(_key, {'enabled': change.nextState.enabled});
  }

  /// Slim changes in flight per simulator, with the state they aim for.
  /// The slimmed list only updates after the reboot, so a second click (or
  /// the mode switch) meanwhile would reboot the simulator again.
  final _changing = <String, ({bool on, Future<void> done})>{};

  /// Slims or restores one simulator, keeping its stream. A call while the
  /// same change runs waits for it (an agent's `set_slim`, a scenario's
  /// slim step); one for the opposite state returns at once. Throws a
  /// [DeviceBusyError], changing nothing, while the device is busy.
  Future<void> setSlim(Device device, {required bool on}) async {
    if (device.os != DeviceOs.ios || device.type.isPhysical) return;
    if (_changing[device.id] case final running?) {
      if (running.on == on) await running.done;
      return;
    }
    if (_devices.stateValue.slimmed.contains(device.id) == on) return;
    if (_devices.isBusy(device)) throw DeviceBusyError(device);
    final done = _apply(device, on: on);
    _changing[device.id] = (on: on, done: done);
    try {
      await done;
    } finally {
      _changing.remove(device.id);
    }
  }

  Future<void> _apply(Device device, {required bool on}) async {
    final reopen = _streams.stateValue.isOpen(device.id);
    if (reopen) await _streams.closeStream(device.id);
    // Busy since (a click while the stream closed): nothing changed, but
    // the stream comes back.
    final applied = await _devices.setSlim(device, on: on);
    if (reopen) {
      // After the reboot, so the old boot is not reopened.
      _streams
        ..openWhenBooted(device)
        ..onDevices(_devices.stateValue.all);
    }
    if (!applied) throw DeviceBusyError(device);
  }

  /// Switches the mode and moves every streamed simulator to it, one
  /// reboot at a time. Simulators started later follow the mode at launch.
  Future<void> setMode({required bool enabled}) async {
    if (stateValue.applying) return;
    emit(SlimModeState(enabled: enabled, applying: true));
    try {
      final simulators = [
        for (final entry in _streams.stateValue.entries)
          if (entry.device.os == DeviceOs.ios && !entry.device.type.isPhysical)
            entry.device,
      ];
      for (final device in simulators) {
        try {
          await setSlim(device, on: enabled);
        } on DeviceBusyError {
          // Busy with a start or stop: the others still switch.
        }
      }
    } finally {
      if (!isClosed) emit(SlimModeState(enabled: enabled));
    }
  }
}
