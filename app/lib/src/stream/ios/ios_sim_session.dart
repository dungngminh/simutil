import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:simutil_apple/simutil_apple.dart';
import 'package:simutil_core/simutil_core.dart';

import 'package:simutil_app/src/stream/device_rotation.dart';
import 'package:simutil_app/src/stream/stream_fps.dart';
import 'package:simutil_app/src/stream/ios/apple_chrome.dart';
import 'package:simutil_app/src/stream/ios/sim_camera.dart';

/// [DeviceSession] for a booted iOS simulator, backed by the native
/// `SimStreamPlugin` (macOS): the framebuffer is a Flutter texture and input
/// goes through SimulatorKit's HID client.
class IosSimSession with DeviceClipboard implements DeviceSession {
  /// Creates a session for simulator [udid]; call [start] to connect.
  IosSimSession(this.udid, {required CommandExec exec})
    : _exec = exec,
      _recorder = SimulatorRecorder(udid) {
    _ensureHandler();
  }

  /// Simulator UDID.
  final String udid;
  final CommandExec _exec;
  final SimulatorRecorder _recorder;

  static const _channel = MethodChannel('simutil/ios_stream');
  static final _active = <String, IosSimSession>{};
  static var _handlerSet = false;

  /// Set by Xcode 27 Device Hub when it takes over input from the legacy HID
  /// path (see serve-sim `device-hub-input.ts`).
  static const _deviceHubInputKey = 'com.apple.coredevice.dtuhidd.active';

  final _statusController = StreamController<SessionStatus>.broadcast();
  SessionStatus _status = const SessionConnecting();
  bool _inputBlocked = false;

  /// Set by [stop]; a [start] still running then backs out. Sessions are
  /// single-use, like the others: [stop] also closes [statusChanges], and
  /// the grid creates a new session for every open.
  bool _stopped = false;
  int? _width;
  int? _height;

  /// Texture id once [start] succeeded.
  int? textureId;

  /// Apple's device frame, when Xcode has one for this device type.
  AppleChrome? chrome;

  /// Quarter turns clockwise that show the framebuffer upright. It stays
  /// portrait while the app on screen turns (UI orientation), so the stream
  /// is turned to match. On an iPhone Duo the stream comes upright, and
  /// these turn its 3D view instead.
  final quarterTurns = ValueNotifier<int>(0);

  /// Whether this simulator is an iPhone Duo (two screens and a hinge).
  bool isDuo = false;

  /// An iPhone Duo's hinge angle in degrees, 0 closed .. 180 flat; the
  /// stream follows the panel SpringBoard lights.
  final hinge = ValueNotifier<double>(180);

  static void _ensureHandler() {
    if (_handlerSet) return;
    _handlerSet = true;
    _channel.setMethodCallHandler((call) async {
      final args = (call.arguments as Map).cast<String, Object?>();
      final session = _active[args['udid']];
      switch (call.method) {
        case 'size':
          session?._live(args['width']! as int, args['height']! as int);
        case 'orientation' when args['turns'] is int:
          session?.quarterTurns.value = args['turns']! as int;
        case 'orientation':
          session?.quarterTurns.value = switch (args['orientation']) {
            2 => 2, // upside down
            3 => 1, // landscape left
            4 => 3, // landscape right
            _ => 0,
          };
      }
    });
  }

  void _emit(SessionStatus status) {
    _status = status;
    if (!_statusController.isClosed) _statusController.add(status);
  }

  void _live(int width, int height) {
    _width = width;
    _height = height;
    _emit(
      SessionLive(width: width, height: height, inputBlocked: _inputBlocked),
    );
  }

  @override
  String get deviceId => udid;

  @override
  List<DeviceButton> get buttons => const [
    DeviceButton.home,
    DeviceButton.recents,
    DeviceButton.lock,
  ];

  @override
  SessionStatus get status => _status;

  @override
  Stream<SessionStatus> get statusChanges => _statusController.stream;

  @override
  Future<void> start() async {
    if (_stopped) return;
    _emit(const SessionConnecting());
    _active[udid] = this;
    _inputBlocked = await _isInputShadowed();
    // Closed while asking xcrun (up to 10 s): the native stop already ran
    // and found nothing, so starting now would leave a capture behind.
    if (_stopped) return _deactivate();
    try {
      final result = (await _channel.invokeMapMethod<String, Object?>('start', {
        'udid': udid,
      }))!;
      if (_stopped) {
        _deactivate();
        await _channel.invokeMethod<void>('stop', {'udid': udid});
        return;
      }
      textureId = result['textureId']! as int;
      isDuo = result['duo'] == true;
      // A Duo's input goes through its own HID bridge, not the legacy path.
      if (isDuo) _inputBlocked = false;
      if (result['hinge'] case final num angle) hinge.value = angle.toDouble();
      setFrameCounter(this, _framesShown);
      chrome ??= await AppleChrome.load(
        _channel,
        udid,
      ).catchError((Object _) => null);
      final width = result['width']! as int;
      final height = result['height']! as int;
      if (width > 0 && height > 0) _live(width, height);
    } on PlatformException catch (e) {
      _active.remove(udid);
      _emit(SessionFailed(e.message ?? e.code));
    }
  }

  /// Stops routing the native `size` events here (a newer session for the
  /// same simulator may have taken over).
  void _deactivate() {
    if (_active[udid] == this) _active.remove(udid);
  }

  Future<int> _framesShown() async =>
      await _channel.invokeMethod<int>('frames', {'udid': udid}) ?? 0;

  /// Re-reads the Device Hub flag, which Xcode can set after [start], and
  /// re-emits [SessionLive] when it changed. Returns whether input is blocked.
  Future<bool> refreshInputBlocked() async {
    if (isDuo) return false;
    final blocked = await _isInputShadowed();
    if (blocked != _inputBlocked) {
      _inputBlocked = blocked;
      if (_status is SessionLive) _live(_width!, _height!);
    }
    return blocked;
  }

  Future<bool> _isInputShadowed() async {
    try {
      final result = await _simctlSpawn([
        'notifyutil',
        '-g',
        _deviceHubInputKey,
      ]);
      return result.stdout.trim() == '$_deviceHubInputKey 1';
    } catch (e) {
      debugPrint('Device Hub input check failed for $udid: $e');
      return false;
    }
  }

  /// Resets the Device Hub flag, restarts backboardd (closes running apps)
  /// and reconnects the HID client.
  @override
  Future<void> repairInput() async {
    await _simctlSpawn(['notifyutil', '-s', _deviceHubInputKey, '0']);
    await _simctlSpawn([
      'launchctl',
      'kickstart',
      '-k',
      'system/com.apple.backboardd',
    ]);
    await _channel.invokeMethod<void>('stop', {'udid': udid});
    await Future<void>.delayed(const Duration(seconds: 2));
    await start();
  }

  Future<CommandResult> _simctlSpawn(List<String> args) => _exec.run(
    'xcrun',
    arguments: ['simctl', 'spawn', udid, ...args],
    timeout: const Duration(seconds: 10),
  );

  /// Frames come scaled to fit [width] x [height] pixels (never up), the
  /// size the view takes on screen.
  void setViewSize(int width, int height) => _channel.invokeMethod<void>(
    'view_size',
    {'udid': udid, 'width': width, 'height': height},
  );

  @override
  void touch(TouchPhase phase, double x, double y) {
    if (_width == null || _height == null) return;
    _channel.invokeMethod<void>('touch', {
      'udid': udid,
      'phase': phase.name,
      'x': x.clamp(0.0, 1.0),
      'y': y.clamp(0.0, 1.0),
    });
  }

  /// Turns the simulator a quarter turn, like Simulator's Device > Rotate
  /// Left / Right. Apps that support the new orientation turn, and
  /// [quarterTurns] follows them.
  Future<void> rotate(RotateDirection direction) async {
    // devicectl does nothing to an iPhone Duo; its own HID bridge turns it.
    if (isDuo) {
      try {
        return await _channel.invokeMethod<void>('rotate', {
          'udid': udid,
          'direction': direction.name,
        });
      } on PlatformException catch (e) {
        throw StateError(e.message ?? e.code);
      }
    }
    final result = await _exec.run(
      'xcrun',
      arguments: [
        'devicectl', 'device', 'orientation', 'rotate', direction.name, //
        '-d', udid, '-q',
      ],
      timeout: const Duration(seconds: 15),
      priority: CommandPriority.interactive,
    );
    if (!result.success) throw StateError(result.stderr.trim());
  }

  /// Opens the iPhone Duo 3D view drawn at [width] x [height] pixels;
  /// returns its texture id. Throws a [PlatformException] when this Xcode
  /// has no model of the device.
  Future<int> open3d(int width, int height) async =>
      (await _channel.invokeMethod<int>('duo3d_open', {
        'udid': udid,
        'width': width,
        'height': height,
      }))!;

  void resize3d(int width, int height) => _channel.invokeMethod<void>(
    'duo3d_size',
    {'udid': udid, 'width': width, 'height': height},
  );

  /// A pointer on the 3D view at ([x], [y]) normalized to it; true when it
  /// is on a screen (a down there starts a touch).
  Future<bool> touch3d(TouchPhase phase, double x, double y) async =>
      await _channel.invokeMethod<bool>('duo3d_touch', {
        'udid': udid,
        'phase': phase.name,
        'x': x,
        'y': y,
      }) ??
      false;

  Future<void> close3d() =>
      _channel.invokeMethod<void>('duo3d_close', {'udid': udid});

  /// Folds an iPhone Duo to [angle] degrees (clamped to 0..180); the
  /// simulator sweeps there, swapping screens at about 85°.
  Future<void> setHinge(double angle) async {
    if (!isDuo) throw StateError('$udid is not an iPhone Duo');
    hinge.value = angle.clamp(0.0, 180.0);
    await _channel.invokeMethod<void>('hinge', {
      'udid': udid,
      'angle': hinge.value,
    });
  }

  @override
  void press(DeviceButton button) {
    _channel.invokeMethod<void>('press', {'udid': udid, 'button': button.name});
  }

  /// Types [text] as hardware-keyboard key presses (US layout, ASCII, plus
  /// the AppKit function-key characters for arrows, home / end, page up /
  /// down and forward delete); backspace is `\b`, escape `\x1b`.
  /// Calls type in order: the plugin runs each on a concurrent queue.
  Future<void> typeText(String text) => _typing = _typing
      .catchError((_) {})
      .then(
        (_) =>
            _channel.invokeMethod<void>('type', {'udid': udid, 'text': text}),
      );

  Future<void> _typing = Future.value();

  /// Presses Cmd+C, then reads the pasteboard once the app had time to
  /// write it. Reports only new text: with nothing selected Cmd+C copies
  /// nothing, and the old pasteboard must not replace the host's.
  /// ponytail: fixed wait, and copying the text already on the pasteboard
  /// reports nothing; simctl has no pasteboard change count to go by.
  @override
  Future<void> copy() async {
    final before = await _pasteboard();
    await _command('c');
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final after = await _pasteboard();
    if (after != null && after.isNotEmpty && after != before) {
      reportCopy(after);
    }
  }

  Future<String?> _pasteboard() async {
    final result = await _exec.run(
      'xcrun',
      arguments: ['simctl', 'pbpaste', udid],
      timeout: const Duration(seconds: 10),
    );
    return result.success ? result.stdout : null;
  }

  @override
  Future<void> selectAll() => _command('a');

  /// `simctl pbcopy` reads stdin: the shell pipes [text] in as an argument,
  /// never as script. Without a UTF-8 locale (an app opened from Finder has
  /// none) pbcopy garbles anything outside ASCII.
  @override
  Future<void> paste(String text) async {
    final result = await _exec.run(
      '/bin/sh',
      arguments: [
        '-c',
        r'printf %s "$1" | LC_ALL=en_US.UTF-8 xcrun simctl pbcopy "$2"',
        'sh',
        text,
        udid,
      ],
      timeout: const Duration(seconds: 10),
    );
    if (!result.success) throw StateError(result.stderr.trim());
    await _command('v');
  }

  Future<void> _command(String key) =>
      _channel.invokeMethod<void>('command', {'udid': udid, 'key': key});

  /// The frontmost app's accessibility elements, frames normalized 0..1.
  Future<List<UiElement>> accessibilityElements() async {
    final raw =
        await _channel.invokeListMethod<Map<Object?, Object?>>(
          'accessibility',
          {'udid': udid},
        ) ??
        const [];
    return [
      for (final e in raw)
        // Skips an element the plugin sent without a usable frame.
        if (e case {
          'left': final num left,
          'top': final num top,
          'right': final num right,
          'bottom': final num bottom,
        })
          UiElement(
            label: e['label'] as String? ?? '',
            id: e['id'] as String? ?? '',
            value: e['value'] as String? ?? '',
            role: e['role'] as String? ?? '',
            left: left.toDouble(),
            top: top.toDouble(),
            right: right.toDouble(),
            bottom: bottom.toDouble(),
            handle: e['handle'] as int?,
          ),
    ];
  }

  /// Presses [element] through accessibility (AXPress), the way VoiceOver
  /// activates it; false when it came from an older tree or will not press.
  Future<bool> pressElement(UiElement element) async {
    final handle = element.handle;
    if (handle is! int) return false;
    return await _channel.invokeMethod<bool>('press_element', {
          'udid': udid,
          'handle': handle,
        }) ??
        false;
  }

  @override
  bool get isRecording => _recorder.isRecording;

  @override
  Future<void> startRecording(String path) => _recorder.start(path);

  @override
  Future<String?> stopRecording() => _recorder.stop();

  @override
  Future<void> stop() async {
    _stopped = true;
    await _recorder.stop();
    _deactivate();
    removeFrameCounter(this, _framesShown);
    await _channel.invokeMethod<void>('stop', {'udid': udid});
    // Closing the stream turns the simulator's camera (and webcam) off too.
    await SimCamera.stop(udid);
    await closeClipboard();
    await _statusController.close();
    hinge.dispose();
  }
}
