import 'dart:async';
import 'dart:io';

import 'package:bloc_signals/bloc_signals.dart';
import 'package:flutter/foundation.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:simutil_adb/simutil_adb.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:window_manager/window_manager.dart';

import 'package:simutil_app/src/automation/app_automation.dart';
import 'package:simutil_app/src/devices/slim_mode_cubit.dart';
import 'package:simutil_app/src/app.dart';
import 'package:simutil_app/src/devices/devices_cubit.dart';
import 'package:simutil_app/src/di.dart';
import 'package:simutil_app/src/logging/bloc_log.dart';
import 'package:simutil_app/src/logging/debug_log.dart';
import 'package:simutil_app/src/maestro/maestro_runner.dart';
import 'package:simutil_app/src/mcp/mcp_server.dart';
import 'package:simutil_app/src/mcp/simutil_tools.dart';
import 'package:simutil_app/src/mcp/tools/tool_context.dart';
import 'package:simutil_app/src/recording/grid_recorder.dart';
import 'package:simutil_app/src/scenarios/scenario_runs_cubit.dart';
import 'package:simutil_app/src/settings/device_settings_cubit.dart';
import 'package:simutil_app/src/settings/view_settings_cubit.dart';
import 'package:simutil_app/src/stream/ios/sim_camera.dart';
import 'package:simutil_app/src/stream/streams_cubit.dart';
import 'package:simutil_app/src/stream/touch_marks.dart';
import 'package:simutil_app/src/ui/shared/device_actions.dart';
import 'package:simutil_app/src/update/app_update_cubit.dart';
import 'package:simutil_app/src/windows/device_window_app.dart';
import 'package:simutil_app/src/windows/device_windows.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // A device window's engine starts with `multi_window <id> <arguments>`.
  if (args.firstOrNull == 'multi_window') {
    final window = await WindowController.fromCurrentEngine();
    if (DeviceWindows.deviceOf(window.arguments) case final device?) {
      return runDeviceWindow(window, device);
    }
  }
  await windowManager.ensureInitialized();
  await configureDependencies();
  final debugLog = getIt<DebugLog>();
  BlocSignalObserver.addObserver(
    BlocLogObserver(
      print: (line) {
        if (kDebugMode) debugPrint(line);
        debugLog.add(DebugSource.state, line);
      },
    ),
  );

  getIt<AppUpdateCubit>().check();
  final devices = getIt<DevicesCubit>()..start();
  final streams = getIt<StreamsCubit>();
  devices.state.subscribe((state) {
    streams.onDevices(state.all);
    SimCamera.onDevices(state.all);
  });
  // Devices to stream in their own window again once booted, after an
  // action a window handed over; the value marks the request, so an older
  // one's expiry leaves a newer one alone.
  final reopenInWindow = <String, Object>{};
  // Window actions and reopening windows still running: the window that
  // handed them over is gone, so with the main window hidden there may be
  // no window left, yet SimUtil must not quit before they are done.
  var holds = 0;
  var keptRunning = false;
  bool working() => holds > 0 || reopenInWindow.isNotEmpty;
  late final _QuitOnClose quitOnClose;
  Future<void> settled() async {
    if (working() != keptRunning) {
      keptRunning = working();
      // macOS quits when the last visible window closes.
      await _keepRunning(keptRunning);
    }
    // Quit now if nothing is left and the main window is hidden.
    if (!keptRunning) await quitOnClose.onWindowsChanged();
  }

  Future<void> hold(Future<void> Function() work) async {
    holds++;
    await settled();
    try {
      await work();
    } finally {
      holds--;
      await settled();
    }
  }

  void reopenBooted(Iterable<Device> all) {
    if (reopenInWindow.isEmpty) return;
    for (final device in all) {
      if (StreamsCubit.canStream(device) &&
          reopenInWindow.remove(_reopenKey(device)) != null) {
        unawaited(hold(() => getIt<DeviceWindows>().open(device)));
      }
    }
  }

  devices.state.subscribe((state) => reopenBooted(state.all));
  // Closing the window quits, after streams and recordings are released;
  // while device windows are open, or work they handed over still runs, it
  // only hides.
  quitOnClose = _QuitOnClose(quitApp, getIt<DeviceWindows>(), working: working);
  // A device window sends its device back to the grid, and hands over
  // actions that end its stream (it closes itself after handing over).
  await getIt<DeviceWindows>().listen(
    (device) async {
      await windowManager.show(); // it may be hidden
      await windowManager.focus();
      await streams.open(device, here: true);
    },
    onAction: (device, action, settings) => hold(
      () => _runWindowAction(
        device,
        action,
        settings,
        reopenInWindow: (device) {
          final key = _reopenKey(device);
          final request = reopenInWindow[key] = Object();
          // The action may return once the device lists as booted, and
          // then no further change comes to reopen it.
          reopenBooted(devices.stateValue.all);
          // One that does not come back (a failed boot) must not pop up
          // in a window when it boots some other time.
          Timer(const Duration(minutes: 3), () {
            if (reopenInWindow[key] != request) return;
            reopenInWindow.remove(key);
            unawaited(settled());
          });
        },
      ),
    ),
  );
  windowManager.addListener(quitOnClose);
  onWindowsChanged.listen((_) => quitOnClose.onWindowsChanged());
  await windowManager.setPreventClose(true);
  // Cmd+Q, the app menu or the Dock quit without closing the window: the
  // macOS app delegate asks for the release before it terminates.
  _quitChannel.setMethodCallHandler((call) async {
    if (call.method == 'release') await releaseApp();
  });

  // Shared by the MCP tools and the scenario editor.
  final tools = getIt.registerSingleton(
    ToolContext(
      devices: devices,
      streams: streams,
      grid: getIt<GridRecorderCubit>(),
      view: getIt<ViewSettingsCubit>(),
      slim: getIt<SlimModeCubit>(),
      adbPath: () => getIt<AndroidDeviceService>().adbPath,
      automation: appAutomation(
        exec: getIt<CommandExec>(),
        adbPath: () => getIt<AndroidDeviceService>().adbPath,
        session: streams.sessionFor,
      ),
      maestro: getIt<MaestroRunner>(),
      marks: getIt<TouchMarks>(),
      runs: getIt<ScenarioRunsCubit>(),
    ),
  );
  final mcp = getIt.registerSingleton(
    McpServer(
      port:
          int.tryParse(Platform.environment['SIMUTIL_MCP_PORT'] ?? '') ?? 8765,
      tools: simutilTools(tools),
      log: (line, {error = false}) =>
          debugLog.add(DebugSource.mcp, line, error: error),
    ),
    // Registered last, so quitting stops it first: no agent request may
    // open a stream while the cubits close.
    dispose: (server) => server.stop(),
  );
  try {
    await mcp.start();
  } on SocketException catch (e) {
    debugPrint('MCP server not started: $e');
  }

  await windowManager.waitUntilReadyToShow(
    WindowOptions(
      title: 'SimUtil',
      size: Size(1280, 800),
      minimumSize: Size(720, 480),
      center: true,
      // macOS keeps the traffic lights over our own top bar; Windows and
      // Linux keep their native caption buttons.
      titleBarStyle: Platform.isMacOS
          ? TitleBarStyle.hidden
          : TitleBarStyle.normal,
    ),
    () async {
      await windowManager.show();
      await windowManager.focus();
    },
  );

  runApp(const SimutilApp());
}

/// How a reopen request finds its device again: an iOS simulator by its
/// UDID, an Android emulator by its AVD name (its id changes on boot).
String _reopenKey(Device device) =>
    device.os == DeviceOs.android && device.type.isSimulator
    ? 'avd:${device.name}'
    : device.id;

/// Matches `quitChannel` in `macos/Runner/AppDelegate.swift`.
const _quitChannel = MethodChannel('simutil/quit');

/// Tells macOS not to quit when the last visible window closes, while
/// [on]; [_QuitOnClose] quits then instead.
Future<void> _keepRunning(bool on) async {
  if (!Platform.isMacOS) return;
  try {
    await _quitChannel.invokeMethod<void>('keepRunning', on);
  } on MissingPluginException {
    // An older native side: nothing to tell.
  }
}

/// Runs [action], handed over by [device]'s own window, here: the window
/// closes once it has handed it over. Devices that come back are
/// reopened in a window by [reopenInWindow].
Future<void> _runWindowAction(
  Device device,
  DeviceWindowAction action,
  Object? settings, {
  required void Function(Device device) reopenInWindow,
}) async {
  final devices = getIt<DevicesCubit>();
  final deviceSettings = getIt<DeviceSettingsCubit>();
  // The window cannot save its own changes (e.g. a new camera source); it
  // sends the fields it changed.
  if (settings case final Map<String, Object?> changed) {
    deviceSettings.update(
      device,
      (current) => DeviceSettings.fromJson({...current.toJson(), ...changed}),
    );
  }
  try {
    switch (action) {
      case DeviceWindowAction.stop:
        await devices.shutdown(device);
      case DeviceWindowAction.restart:
        await DeviceCommands.forWindow(
          device: device,
          settings: deviceSettings.of(device),
          devices: devices,
          streams: getIt<StreamsCubit>(),
          globalHeadless: getIt<ViewSettingsCubit>().stateValue.headless,
          reopenInWindow: reopenInWindow,
        ).restart();
      case DeviceWindowAction.slim || DeviceWindowAction.unslim:
        await getIt<SlimModeCubit>().setSlim(
          device,
          on: action == DeviceWindowAction.slim,
        );
        reopenInWindow(device);
      case DeviceWindowAction.disconnect:
        await getIt<AndroidDeviceService>().disconnectDevice(device.id);
        await devices.refresh(silent: true);
    }
  } catch (e) {
    devices.notify('${device.name}: $e', error: true);
  }
}

/// Runs [quit] when the main window is closed, or hides it while device
/// [windows] are open and quits once the last of them closes. The Dock icon
/// or a device window's "Back to the main window" shows it again.
class _QuitOnClose with WindowListener {
  _QuitOnClose(this.quit, this.windows, {required this.working});

  final Future<void> Function() quit;
  final DeviceWindows windows;

  /// Whether an action a device window handed over still runs.
  final bool Function() working;
  var _quitting = false;

  /// Hidden by a close click (not minimized); shown again once focused.
  var _hidden = false;

  /// Quits once; further close clicks while quitting are ignored.
  @override
  Future<void> onWindowClose() async {
    if (_quitting) return;
    if (await windows.hasAny()) {
      _hidden = true;
      await windowManager.hide();
      return;
    }
    _quitting = true;
    await quit();
  }

  @override
  void onWindowFocus() => _hidden = false;

  /// A device window opened or closed.
  Future<void> onWindowsChanged() async {
    if (_quitting || !_hidden || working() || await windows.hasAny()) {
      return;
    }
    if (await windowManager.isVisible()) return;
    _quitting = true;
    await quit();
  }
}
