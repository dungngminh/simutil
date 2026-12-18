import 'dart:io';

import 'package:bloc_signals_flutter/bloc_signals_flutter.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:simutil_adb/simutil_adb.dart';
import 'package:simutil_apple/simutil_apple.dart';
import 'package:simutil_app/src/di.dart';
import 'package:simutil_app/src/devices/slim_mode_cubit.dart';
import 'package:simutil_app/src/recording/grid_recorder.dart';
import 'package:simutil_app/src/devices/devices_cubit.dart';
import 'package:simutil_app/src/settings/device_settings_cubit.dart';
import 'package:simutil_app/src/stream/ios/frame_pack.dart';
import 'package:simutil_app/src/stream/ios/iphone_bezels.dart';
import 'package:simutil_app/src/stream/ios/sim_camera.dart';
import 'package:simutil_app/src/stream/streams_cubit.dart';
import 'package:simutil_app/src/ui/shared/device_actions.dart';
import 'package:simutil_app/src/ui/shared/device_recording.dart';
import 'package:simutil_app/src/ui/shared/native_menu.dart';
import 'package:simutil_app/src/devices/device_appearance.dart';
import 'package:simutil_app/src/windows/device_windows.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:tray_manager/tray_manager.dart' as native;

// ponytail: listed once per run, so a camera plugged in later needs an app
// restart; re-list on every menu open if that matters.
Future<List<({String id, String name})>>? _webcams;
Future<List<({String id, String name})>>? _hostWebcams;

/// How long a context menu waits for what it shows before it opens: it
/// opens at the cursor, so waiting longer lands it wherever the mouse went
/// meanwhile. Slower answers fill [_last] for the next open.
const _menuBudget = Duration(milliseconds: 250);

/// Cache key for [device] in [_last], [_revisions] and [_reads]: a
/// running emulator's id is its serial, which the next emulator to boot
/// may get, so its AVD name is part of the key.
String _key(Device device) => '${device.id}\u0000${device.name}';

/// Last answers per device (webcams under `''`), shown while a fresh one
/// is still loading.
final _last = (
  webcams: <({String id, String name})>[],
  simCamera: <String, _SimCameraState>{},
  dark: <String, bool?>{},
);

/// Whether [_last] holds an answer for the webcams.
var _webcamsKnown = false;

/// Per device, how many successful changes (dark mode, camera) were made:
/// a read started before one must not overwrite what it changed.
final _revisions = <String, int>{};

int _revision(String deviceId) => _revisions[deviceId] ?? 0;

/// Reads in flight per kind and device, with the revision they started at.
final _reads = <String, ({int revision, Future<Object?> future})>{};

/// [load]s what [kind] shows for [deviceId] and passes it to [store] unless
/// the device changed meanwhile. A read already in flight is shared while
/// nothing changed. After a change, a new read first waits for the older
/// one to settle: the command queue hands identical background commands
/// the running one's result, which would be the state before the change.
Future<T> _read<T>(
  String kind,
  String deviceId,
  Future<T> Function() load,
  void Function(T value) store,
) {
  final key = '$kind\u0000$deviceId';
  final revision = _revision(deviceId);
  final pending = _reads[key];
  if (pending != null && pending.revision == revision) {
    return pending.future as Future<T>;
  }
  final settled = pending?.future.then((_) {}, onError: (Object _) {});
  final future = (settled ?? Future<void>.value()).then((_) => load());
  _reads[key] = (revision: revision, future: future);
  future
      .then((value) {
        if (_revision(deviceId) == revision) store(value);
      }, onError: (Object _) {})
      .whenComplete(() {
        if (identical(_reads[key]?.future, future)) _reads.remove(key);
      });
  return future;
}

Future<_SimCameraState> _readSimCamera(Device device) => _read(
  'simCamera',
  _key(device),
  () => _simCameraState(device),
  (value) => _last.simCamera[_key(device)] = value,
);

Future<bool?> _readDark(Device device) => _read(
  'dark',
  _key(device),
  () => getIt<DeviceAppearance>().isDark(device),
  (value) => _last.dark[_key(device)] = value,
);

/// After a successful change on [deviceId]: older reads are dropped, and
/// [forget] clears what the change made stale.
void _changed(String deviceId, {void Function()? forget}) {
  _revisions[deviceId] = _revision(deviceId) + 1;
  forget?.call();
}

/// [load]'s value when it arrives within [_menuBudget], else [fallback];
/// [remember] gets it whenever it arrives. When [known] (an earlier answer,
/// e.g. from [prefetchDeviceMenu]), [fallback] is used at once and [load]
/// only refreshes it.
Future<T> _quick<T>(
  Future<T> load,
  T fallback,
  void Function(T value) remember, {
  required bool known,
}) {
  final remembered = load.then((value) {
    remember(value);
    return value;
  });
  if (known) {
    remembered.ignore();
    return Future.value(fallback);
  }
  return remembered
      .timeout(_menuBudget, onTimeout: () => fallback)
      .catchError((Object _) => fallback);
}

Future<List<({String id, String name})>> _quickWebcams() =>
    _quick(_listWebcams(), _last.webcams, (value) {
      _webcamsKnown = true;
      _last.webcams
        ..clear()
        ..addAll(value);
    }, known: _webcamsKnown);

Future<_SimCameraState?> _quickSimCamera(Device device) =>
    _quick<_SimCameraState?>(
      _readSimCamera(device),
      _last.simCamera[_key(device)],
      (_) {},
      known: _last.simCamera.containsKey(_key(device)),
    );

Future<bool?> _quickDark(Device device) => _quick(
  _readDark(device),
  _last.dark[_key(device)],
  (_) {},
  known: _last.dark.containsKey(_key(device)),
);

/// When each device's menu state was last prefetched.
final _prefetched = <String, DateTime>{};

/// Loads what [device]'s context menu shows ahead of a right click (on
/// hover), at most every 10 s per device, so the menu opens at once with
/// fresh values.
void prefetchDeviceMenu(Device device) {
  if (device.state != DeviceState.booted) return;
  final now = DateTime.now();
  final last = _prefetched[device.id];
  if (last != null && now.difference(last) < const Duration(seconds: 10)) {
    return;
  }
  _prefetched[device.id] = now;
  void remember<T>(Future<T> load, void Function(T value) store) =>
      load.then(store).ignore();
  if (device.os == DeviceOs.android && !device.type.isPhysical) {
    remember(_listWebcams(), (value) {
      _webcamsKnown = true;
      _last.webcams
        ..clear()
        ..addAll(value);
    });
  }
  if (_hasSimCamera(device)) _readSimCamera(device).ignore();
  _readDark(device).ignore();
}

bool _hasSimCamera(Device device) =>
    Platform.isMacOS &&
    device.os == DeviceOs.ios &&
    !device.type.isPhysical &&
    device.state == DeviceState.booted;

/// What an iOS simulator's Camera submenu shows: the host webcams, the
/// running feed and the apps that can be launched with it.
typedef _SimCameraState = ({
  List<({String id, String name})> webcams,
  ({String source, String? arg})? current,
  List<({String id, String name})> apps,
});

Future<_SimCameraState> _simCameraState(Device device) async {
  final apps = getIt<IosAutomation>()
      .installedApps(device)
      .catchError((Object _) => <({String id, String name})>[]);
  return (
    webcams: await (_hostWebcams ??= SimCamera.webcams()),
    current: await SimCamera.status(device.id),
    apps: await apps,
  );
}

Future<List<({String id, String name})>> _listWebcams() =>
    _webcams ??= getIt<AndroidDeviceService>().listWebcams();

/// The camera sources of a running device as their own menu (from its
/// stream header). An Android emulator restarts so the camera changes right
/// away; an iOS simulator's feed switches live.
Future<void> showCameraMenu(BuildContext context, Device device) async {
  if (device.os == DeviceOs.ios) {
    final state = await _readSimCamera(device);
    if (!context.mounted) return;
    showNativeMenu(() => [_simCameraItems(context, device, state)]);
    return;
  }
  final webcams = await _listWebcams();
  if (!context.mounted) return;
  final settingsCubit = context.read<DeviceSettingsCubit>();
  showNativeMenu(
    () => [
      _cameraSides(settingsCubit.of(device), webcams, (change) {
        settingsCubit.update(device, change);
        if (context.mounted) DeviceCommands(context, device).restart();
      }),
    ],
  );
}

/// Opens a native context menu for [device] at the cursor: its actions plus
/// per-device settings.
Future<void> showDeviceContextMenu(BuildContext context, Device device) async {
  final emulator = device.os == DeviceOs.android && !device.type.isPhysical;
  // In parallel, each within the menu budget (none when known already).
  final (webcams, simCamera, dark, _) = await (
    emulator
        ? _quickWebcams()
        : Future.value(const <({String id, String name})>[]),
    _hasSimCamera(device)
        ? _quickSimCamera(device)
        : Future<_SimCameraState?>.value(),
    // Null when the device cannot tell (or switch): no menu entry then.
    _quickDark(device),
    // A device window never loads the lists (its main window watches the
    // devices): load them once so slim state and busy flags are right. A
    // failed load still opens the menu, with what is known.
    getIt<DeviceWindows>().inWindow
        ? context
              .read<DevicesCubit>()
              .refresh(silent: true)
              .catchError((Object _) {})
              .timeout(_menuBudget, onTimeout: () {})
        : Future<void>.value(),
  ).wait;
  if (!context.mounted) return;
  final settingsCubit = context.read<DeviceSettingsCubit>();
  void set(DeviceSettings Function(DeviceSettings) change) =>
      settingsCubit.update(device, change);
  final busy = context.read<DevicesCubit>().stateValue.busy.contains(device.id);

  showNativeMenu(
    () => [
      _actionItems(context, device),
      if (!busy) _deviceItems(context, device),
      // A cached value may be from before the device stopped.
      if (!busy && dark != null && DeviceAppearance.supports(device))
        [_darkModeItem(context, device, dark)],
      if (!device.type.isPhysical) _launchItems(context, device, set),
      if (emulator)
        [
          menuSubmenu(
            'Camera (next boot)',
            _cameraSides(settingsCubit.of(device), webcams, set),
          ),
        ],
      if (simCamera != null)
        [menuSubmenu('Camera', _simCameraItems(context, device, simCamera))],
      _streamItems(context, device, set),
      if (!device.type.isPhysical && !busy) _deleteItems(context, device),
    ],
  );
}

/// Start / Stream / Stop, Restart, and controls for an open stream.
List<native.MenuItem> _actionItems(BuildContext context, Device device) {
  final devices = context.read<DevicesCubit>();
  final streams = context.read<StreamsCubit>();
  final commands = DeviceCommands(context, device);
  final session = streams.sessionFor(device.id);
  final idle = !devices.stateValue.busy.contains(device.id);
  return [
    for (final action in deviceActions(context, device, devices.stateValue))
      menuItem(action.label, action.onPressed),
    if (idle && !device.type.isPhysical && device.state == DeviceState.booted)
      menuItem('Restart', commands.restart),
    if (session != null) ...[
      // One recording at a time: no Record while the grid or another device
      // records.
      // The same check the toggle makes, so the label says what a click
      // does (a recording that ended by itself still shows on the tile).
      if (streams.isRecording(device.id) ||
          !(context.read<GridRecorderCubit>().isRecording ||
              streams.stateValue.entries.any(
                (e) => e.recording && e.device.id != device.id,
              )))
        menuItem(
          streams.isRecording(device.id) ? 'Stop recording' : 'Record',
          () => toggleDeviceRecording(context, streams, device.id),
        ),
      menuItem('Close stream', () => streams.closeStream(device.id)),
      if (session.status case SessionLive(inputBlocked: true))
        menuItem('Repair input (restarts apps)', session.repairInput),
    ],
  ];
}

/// Copy id, iOS slim mode.
List<native.MenuItem> _deviceItems(BuildContext context, Device device) {
  final devices = context.read<DevicesCubit>();
  final streams = context.read<StreamsCubit>();
  final slimMode = context.read<SlimModeCubit>();
  final slim = devices.stateValue.slimmed.contains(device.id);
  final inWindow = getIt<DeviceWindows>().inWindow;
  return [
    menuItem(
      device.os == DeviceOs.ios ? 'Copy UDID' : 'Copy serial',
      () => Clipboard.setData(ClipboardData(text: device.id)),
    ),
    if (device.os == DeviceOs.ios && !device.type.isPhysical)
      menuItem(
        slim ? 'Restore services (reboots)' : 'Slim (reboots)',
        () => inWindow
            ? getIt<DeviceWindows>().handOver(
                device,
                slim ? DeviceWindowAction.unslim : DeviceWindowAction.slim,
              )
            : slimMode.setSlim(device, on: !slim),
      ),
    if (device.os == DeviceOs.android &&
        device.type.isPhysical &&
        device.id.contains(':'))
      menuItem('Disconnect (Wi-Fi)', () async {
        if (inWindow) {
          return getIt<DeviceWindows>().handOver(
            device,
            DeviceWindowAction.disconnect,
          );
        }
        await streams.closeStream(device.id);
        await getIt<AndroidDeviceService>().disconnectDevice(device.id);
        await devices.refresh(silent: true);
      }),
  ];
}

/// Switches [device] between light and dark mode ([dark] is its current
/// mode); a failure shows as a notice.
native.MenuItem _darkModeItem(BuildContext context, Device device, bool dark) {
  final devices = context.read<DevicesCubit>();
  return menuCheck('Dark mode', dark, () async {
    try {
      await getIt<DeviceAppearance>().setDark(device, dark: !dark);
      _changed(_key(device), forget: () => _last.dark[_key(device)] = !dark);
    } catch (e) {
      devices.notify('$e', error: true);
    }
  });
}

/// Headless for every start, and one-off launch modes for a shut-down
/// Android emulator.
List<native.MenuItem> _launchItems(
  BuildContext context,
  Device device,
  void Function(DeviceSettings Function(DeviceSettings)) set,
) {
  final commands = DeviceCommands(context, device);
  return [
    menuCheck(
      'Start headless',
      commands.headless,
      () => set((s) => s.copyWith(headless: () => !commands.headless)),
    ),
    if (device.os == DeviceOs.android &&
        device.state == DeviceState.shutdown &&
        !context.read<DevicesCubit>().stateValue.busy.contains(device.id)) ...[
      menuItem('Launch with Cold Boot', () => commands.start(coldBoot: true)),
      menuItem('Launch with No Audio', () => commands.start(noAudio: true)),
      menuItem(
        'Launch with Cold Boot and No Audio',
        () => commands.start(coldBoot: true, noAudio: true),
      ),
    ],
  ];
}

/// Back / front camera source of an Android emulator, used from its next
/// boot: the AVD default, the emulator's fake camera, a host webcam, an
/// image or a video file.
List<native.MenuItem> _cameraSides(
  DeviceSettings settings,
  List<({String id, String name})> webcams,
  void Function(DeviceSettings Function(DeviceSettings)) set,
) {
  native.MenuItem side(
    String label,
    String? current, {
    required bool back,
    required void Function(String? source) pick,
  }) {
    native.MenuItem file(String kind, String title, List<String> extensions) {
      final picked = current?.startsWith('$kind:') ?? false;
      return menuCheck(
        picked
            ? '$title: ${current!.split(Platform.pathSeparator).last}'
            : '$title…',
        picked,
        () async {
          final file = await openFile(
            acceptedTypeGroups: [
              XTypeGroup(label: title, extensions: extensions),
            ],
          );
          if (file != null) pick('$kind:${file.path}');
        },
      );
    }

    return menuSubmenu(label, [
      menuCheck('AVD default', current == null, () => pick(null)),
      menuCheck('Emulated', current == 'emulated', () => pick('emulated')),
      if (back)
        menuCheck(
          'Virtual scene',
          current == 'virtualscene',
          () => pick('virtualscene'),
        ),
      menuCheck('Off', current == 'none', () => pick('none')),
      for (final cam in webcams)
        menuCheck(cam.name, current == cam.id, () => pick(cam.id)),
      file('image', 'Image', const ['png', 'jpg', 'jpeg']),
      file('video', 'Video', const ['mp4', 'mov', 'webm']),
    ]);
  }

  return [
    side(
      'Back camera',
      settings.cameraBack,
      back: true,
      pick: (v) => set((s) => s.copyWith(cameraBack: () => v)),
    ),
    side(
      'Front camera',
      settings.cameraFront,
      back: false,
      pick: (v) => set((s) => s.copyWith(cameraFront: () => v)),
    ),
  ];
}

/// Camera of an iOS simulator: pick a host webcam, image or video to feed
/// it, then launch an app reading that feed (serve-sim's camera injector).
List<native.MenuItem> _simCameraItems(
  BuildContext context,
  Device device,
  _SimCameraState state,
) {
  final devices = context.read<DevicesCubit>();
  final current = state.current;
  Future<void> guard(String done, Future<void> Function() action) async {
    try {
      await action();
      // The next menu reads the camera afresh.
      _changed(
        _key(device),
        forget: () => _last.simCamera.remove(_key(device)),
      );
      devices.notify(done);
    } on Object catch (e) {
      final message = e is StateError ? e.message : '$e';
      devices.notify('Camera: $message', error: true);
    }
  }

  void feed(String source, String? arg, String label) => guard(
    'Simulator camera: $label',
    () => SimCamera.setSource(device.id, source, arg),
  );

  native.MenuItem file(String kind, String title, List<String> extensions) {
    final picked = current?.source == kind;
    return menuCheck(
      picked
          ? '$title: ${current!.arg!.split(Platform.pathSeparator).last}'
          : '$title…',
      picked,
      () async {
        final file = await openFile(
          acceptedTypeGroups: [
            XTypeGroup(label: title, extensions: extensions),
          ],
        );
        if (file != null) feed(kind, file.path, file.name);
      },
    );
  }

  return [
    for (final cam in state.webcams)
      menuCheck(
        cam.name,
        current?.source == 'webcam' && current?.arg == cam.id,
        () => feed('webcam', cam.id, cam.name),
      ),
    file('image', 'Image', const ['png', 'jpg', 'jpeg', 'heic']),
    file('video', 'Video', const ['mp4', 'mov', 'm4v']),
    if (current != null) ...[
      menuSubmenu('Open app with camera', [
        for (final app in state.apps)
          menuItem(
            app.name,
            () => guard(
              'Launched ${app.name} with the camera',
              () => SimCamera.launch(getIt<IosAutomation>(), device, app.id),
            ),
          ),
        if (state.apps.isEmpty) menuItem('No apps installed', null),
      ]),
      menuItem(
        'Turn off camera',
        () => guard('Simulator camera off', () => SimCamera.stop(device.id)),
      ),
    ],
  ];
}

/// Device frame, and the scrcpy options of an Android stream; they apply
/// the next time the stream opens.
List<native.MenuItem> _streamItems(
  BuildContext context,
  Device device,
  void Function(DeviceSettings Function(DeviceSettings)) set,
) {
  final streams = context.read<StreamsCubit>();
  final settings = context.read<DeviceSettingsCubit>().of(device);
  return [
    menuCheck(
      'Show device frame',
      settings.showFrame,
      () => set((s) => s.copyWith(showFrame: !s.showFrame)),
    ),
    if (Platform.isMacOS &&
        device.os == DeviceOs.ios &&
        !device.type.isPhysical)
      ..._framePackItems(context, device, settings, set),
    if (device.os == DeviceOs.android)
      menuSubmenu('scrcpy options', [
        menuSubmenu('Resolution', [
          for (final size in const [720, 1080, 1280, 1920, 0])
            menuCheck(
              size == 0 ? 'Native' : '$size px',
              settings.maxSize == size,
              () => set((s) => s.copyWith(maxSize: size)),
            ),
        ]),
        menuSubmenu('Frame rate', [
          for (final fps in const [30, 60, 120])
            menuCheck(
              '$fps fps',
              settings.maxFps == fps,
              () => set((s) => s.copyWith(maxFps: fps)),
            ),
        ]),
        menuSubmenu('Bit rate', [
          for (final mbps in const [4, 8, 16, 24])
            menuCheck(
              '$mbps Mbps',
              settings.bitRateMbps == mbps,
              () => set((s) => s.copyWith(bitRateMbps: mbps)),
            ),
        ]),
        menuCheck(
          'Show touches',
          settings.showTouches,
          () => set((s) => s.copyWith(showTouches: !s.showTouches)),
        ),
        menuCheck(
          'Stay awake',
          settings.stayAwake,
          () => set((s) => s.copyWith(stayAwake: !s.stayAwake)),
        ),
        menuCheck(
          'Turn device screen off',
          settings.turnScreenOff,
          () => set((s) => s.copyWith(turnScreenOff: !s.turnScreenOff)),
        ),
        menuCheck(
          'Screen off when stream closes',
          settings.powerOffOnClose,
          () => set((s) => s.copyWith(powerOffOnClose: !s.powerOffOnClose)),
        ),
        if (streams.sessionFor(device.id) != null)
          menuItem('Restart stream with new options', () async {
            await streams.closeStream(device.id);
            await streams.open(device);
          }),
      ]),
  ];
}

/// Frame colour of an Apple Watch frame or an iPhone bezel.
List<native.MenuItem> _framePackItems(
  BuildContext context,
  Device device,
  DeviceSettings settings,
  void Function(DeviceSettings Function(DeviceSettings)) set,
) {
  final status = context.read<StreamsCubit>().sessionFor(device.id)?.status;
  final watch = switch (status) {
    SessionLive(:final width, :final height) => getIt<FramePack>().match(
      width: width,
      height: height,
      deviceName: device.name,
    ),
    _ => null,
  };
  final bezel = switch (status) {
    SessionLive(:final width, :final height) =>
      getIt<IphoneBezels>()
          .match(device.name)
          ?.fitting(Size(width.toDouble(), height.toDouble())),
    _ => null,
  };
  final (colors, shown) = switch ((watch, bezel)) {
    (final w?, _) => (
      w.colors,
      w.colors.contains(settings.frameColor)
          ? settings.frameColor
          : w.colors.firstOrNull,
    ),
    (_, final b?) => (b.colors, b.colorFor(settings.frameColor)),
    _ => (const <String>[], null),
  };
  return [
    if (colors.length > 1)
      menuSubmenu('Frame colour', [
        for (final color in colors)
          menuCheck(
            color,
            color == shown,
            () => set((s) => s.copyWith(frameColor: () => color)),
          ),
      ]),
  ];
}

/// Wipe data and Delete; only when shut down.
List<native.MenuItem> _deleteItems(BuildContext context, Device device) {
  if (device.state != DeviceState.shutdown) {
    return [menuItem('Wipe data / Delete (shut down first)', null)];
  }
  final devices = context.read<DevicesCubit>();
  return [
    menuItem('Wipe data', () => devices.wipeData(device)),
    menuItem('Delete “${device.name}”', () => devices.delete(device)),
  ];
}
