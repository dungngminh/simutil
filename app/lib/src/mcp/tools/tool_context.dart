import 'dart:async';
import 'dart:convert';

import 'package:simutil_app/src/devices/slim_mode_cubit.dart';
import 'package:simutil_app/src/devices/devices_cubit.dart';
import 'package:simutil_app/src/maestro/maestro_runner.dart';
import 'package:simutil_app/src/recording/grid_recorder.dart';
import 'package:simutil_app/src/scenarios/scenario_runs_cubit.dart';
import 'package:simutil_app/src/settings/view_settings_cubit.dart';
import 'package:simutil_app/src/stream/ios/ios_device_session.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_app/src/stream/streams_cubit.dart';
import 'package:simutil_app/src/stream/touch_marks.dart';
import 'package:simutil_core/simutil_core.dart';

/// `device` argument shared by tools that act on one device.
const deviceArg = {
  'device': {
    'type': 'string',
    'description': 'Device id (adb serial / simulator UDID) or name',
  },
};

/// Schema of a coordinate normalized to 0..1.
const point = {'type': 'number', 'minimum': 0, 'maximum': 1};

/// App state the MCP tools read and drive, plus helpers they share.
class ToolContext {
  const ToolContext({
    required this.devices,
    required this.streams,
    required this.grid,
    required this.view,
    required this.slim,
    required this.adbPath,
    required this.automation,
    required this.maestro,
    this.marks,
    this.runs,
  });

  final DevicesCubit devices;
  final StreamsCubit streams;
  final GridRecorderCubit grid;
  final ViewSettingsCubit view;
  final SlimModeCubit slim;
  final String Function() adbPath;
  final DeviceAutomation automation;

  /// Runs Maestro flows on devices (replaces the old step scenarios).
  final MaestroRunner maestro;

  /// Where agent touches are shown on stream tiles; null in tests.
  final TouchMarks? marks;

  /// Scenario runs shown in the scenarios panel; null in tests.
  final ScenarioRunsCubit? runs;

  /// MCP text content: [value] as is when a String, else pretty JSON.
  List<Map<String, Object?>> text(Object value) => [
    {
      'type': 'text',
      'text': value is String
          ? value
          : const JsonEncoder.withIndent('  ').convert(value),
    },
  ];

  /// The device named by `args['device']` (id or name).
  Device find(Map<String, Object?> args) {
    final id = args['device'] as String? ?? '';
    for (final d in devices.stateValue.all) {
      if (d.id == id || d.name == id) return d;
    }
    throw ArgumentError('Unknown device "$id"; call list_devices');
  }

  /// How long [live] waits for a stream to open.
  static const _startupDeadline = Duration(seconds: 30);

  /// Opens a stream when needed and waits until input works. A failed stream
  /// (e.g. opened while an emulator was still offline) is reopened once.
  Future<DeviceSession> live(Device device) async {
    // Also a start that failed before it had a session.
    if (_status(device.id) is SessionFailed) {
      await streams.closeStream(device.id);
    }
    // Opening (here, or by someone else: a click, a headless start, another
    // call) may wait long for its session, e.g. a physical iPhone for the
    // Camera permission: give up after [_startupDeadline].
    final opening = () async {
      if (!streams.stateValue.isOpen(device.id)) {
        // False: [StreamsCubit.open] showed its window instead, which runs
        // its own engine and session that this one cannot reach.
        if (!await streams.open(device)) {
          throw StateError(
            '${device.name} is streaming in its own window; move it back '
            'to the main window to control it from here',
          );
        }
      }
      await streams.opened(device.id);
    }();
    final closed = StateError(
      '${device.name}\'s stream was closed while it opened',
    );
    await opening.timeout(
      _startupDeadline,
      onTimeout: () => throw streams.stateValue.isOpen(device.id)
          ? StateError(
              '${device.name} is still connecting; try again in a moment',
            )
          : closed,
    );
    if (!streams.stateValue.isOpen(device.id)) throw closed;
    final session = streams.sessionFor(device.id);
    if (session == null) {
      final status = _status(device.id);
      throw StateError(switch (status) {
        SessionFailed(:final message) => message,
        _ => 'Could not stream ${device.name}',
      });
    }
    if (session.status case SessionConnecting()) {
      await session.statusChanges
          .firstWhere(
            (s) => s is SessionLive || s is SessionFailed,
            // A stopped session closes the stream without a match.
            orElse: () => session.status,
          )
          .timeout(_startupDeadline);
    }
    if (session.status case SessionFailed(:final message)) {
      throw StateError(message);
    }
    return session;
  }

  /// [live], failing when Xcode Device Hub has taken over an iOS simulator's
  /// input (touches would be dropped silently) or for a view-only USB iOS
  /// device.
  Future<DeviceSession> input(Device device) async {
    final session = await live(device);
    if (session is IosDeviceSession) {
      throw StateError(
        '${device.name} is view only: real iOS devices take no input',
      );
    }
    if (session is IosSimSession && await session.refreshInputBlocked()) {
      throw StateError(
        'Input to ${device.name} is blocked by Xcode Device Hub; call '
        'repair_input (restarts backboardd, closing open apps)',
      );
    }
    return session;
  }

  /// Sends a touch to [session] and shows it on the device's stream tile.
  void touch(DeviceSession session, TouchPhase phase, double x, double y) {
    session.touch(phase, x, y);
    marks?.add(session.deviceId, phase, x, y);
  }

  /// Seconds the device has been recording; null when not recording.
  int? recordingSeconds(String deviceId) {
    final since = streams.stateValue.entries
        .where((e) => e.device.id == deviceId)
        .firstOrNull
        ?.recordingSince;
    return since == null ? null : DateTime.now().difference(since).inSeconds;
  }

  /// [deviceId]'s tile status, null when it has none.
  SessionStatus? _status(String deviceId) => streams.stateValue.entries
      .where((e) => e.device.id == deviceId)
      .firstOrNull
      ?.status;
}
