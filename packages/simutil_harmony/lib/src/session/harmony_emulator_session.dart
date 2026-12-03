import 'dart:async';

import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_harmony/src/harmony_device_service.dart';
import 'package:simutil_harmony/src/session/frame_memory.dart';

/// Size of one frame a [HarmonyEmulatorSession] wrote into the shared file.
typedef HarmonyFrame = ({
  /// Frame width in pixels.
  int width,

  /// Frame height in pixels.
  int height,
});

/// Name of the POSIX shared-memory segment the emulator publishes frames in:
/// it uses its own hdc port (`5555` for the first instance), i.e. the port
/// in a device id such as `127.0.0.1:5555`.
String harmonyFrameSegmentName(String deviceId) {
  final port = deviceId.contains(':') ? deviceId.split(':').last : deviceId;
  return '/emu-shm-frame-$port';
}

/// Input plumbing shared by the HarmonyOS session kinds.
///
/// Touches are sent on release (a tap) or as a swipe when the pointer moved;
/// buttons go through the device service's `keyEvent`, which knows the
/// emulator's own CLI and the device's `uitest uiInput`.
abstract class HarmonySessionBase implements DeviceSession {
  /// Creates the session for [deviceId] using [service] for input and size.
  HarmonySessionBase({
    required this.deviceId,
    required HarmonyDeviceService service,
  }) : _service = service;

  @override
  final String deviceId;

  final HarmonyDeviceService _service;

  /// The device service input and sizes go through.
  HarmonyDeviceService get service => _service;

  String? _hdcKey;

  /// The id input goes through: the hdc serial, resolved from an emulator
  /// instance name so touches do not restart the Emulator CLI each time.
  String get hdcKey => _hdcKey ?? deviceId;

  /// Resolves [deviceId] to [hdcKey]; falls back to the given id.
  Future<void> resolveHdcKey() async {
    try {
      _hdcKey = await _service.hdcKeyFor(deviceId);
    } catch (_) {
      _hdcKey = null;
    }
  }

  final _statusController = StreamController<SessionStatus>.broadcast();
  SessionStatus _status = const SessionConnecting();

  /// Screen width in pixels, once [start] learned it.
  int? width;

  /// Screen height in pixels, once [start] learned it.
  int? height;

  bool _stopped = false;

  /// Whether [stop] already ran.
  bool get isStopped => _stopped;

  /// Set by [start] once the media source is ready.
  void emitLive() {
    final (w, h) = (width, height);
    if (w == null || h == null) return;
    emit(SessionLive(width: w, height: h));
  }

  /// Publishes [status]; ignored after [stop] except for failures.
  void emit(SessionStatus status) {
    if (_stopped && status is! SessionFailed) return;
    _status = status;
    if (!_statusController.isClosed) _statusController.add(status);
  }

  /// Publishes [error] as the failure and stops the session.
  Future<void> fail(Object error) async {
    emit(SessionFailed('$error'));
    await stop();
  }

  /// Marks the session stopped before the subclass releases its resources.
  void markStopped() => _stopped = true;

  @override
  List<DeviceButton> get buttons => const [
    DeviceButton.back,
    DeviceButton.home,
    DeviceButton.recents,
    DeviceButton.lock,
    DeviceButton.volumeUp,
    DeviceButton.volumeDown,
  ];

  @override
  SessionStatus get status => _status;

  @override
  Stream<SessionStatus> get statusChanges => _statusController.stream;

  /// The last pointer-down position, normalized.
  double? _downX;
  double? _downY;

  @override
  void touch(TouchPhase phase, double x, double y) {
    final (w, h) = (width, height);
    if (w == null || h == null) return;
    switch (phase) {
      case TouchPhase.down:
        _downX = x;
        _downY = y;
      case TouchPhase.move:
        break;
      case TouchPhase.up:
        final key = hdcKey;
        final fromX = _downX;
        final fromY = _downY;
        _downX = null;
        _downY = null;
        if (fromX == null || fromY == null) return;
        final startX = (fromX * w).round();
        final startY = (fromY * h).round();
        final endX = (x * w).round();
        final endY = (y * h).round();
        final moved = (x - fromX).abs() > 0.01 || (y - fromY).abs() > 0.01;
        _pending = _pending.then((_) {
          if (moved) {
            return _service.swipe(
              key,
              fromX: startX,
              fromY: startY,
              toX: endX,
              toY: endY,
            );
          }
          return _service.tap(key, endX, endY);
        });
        _ignoreInputErrors();
    }
  }

  /// Serializes input calls so a fast drag cannot overtake its tap.
  Future<void> _pending = Future<void>.value();

  /// Input is best-effort: a failed tap must not tear down the stream.
  void _ignoreInputErrors() {
    _pending = _pending.catchError((Object _) {});
  }

  @override
  void press(DeviceButton button) {
    final key = switch (button) {
      DeviceButton.back => 'back',
      DeviceButton.home => 'home',
      DeviceButton.recents => 'recent',
      DeviceButton.lock => 'power',
      DeviceButton.volumeUp => 'volume_up',
      DeviceButton.volumeDown => 'volume_down',
    };
    _pending = _pending.then((_) => _service.keyEvent(hdcKey, key));
    _ignoreInputErrors();
  }

  /// Types [text] on the device.
  void typeText(String text) {
    _pending = _pending.then((_) => _service.inputText(hdcKey, text));
    _ignoreInputErrors();
  }

  @override
  Future<void> repairInput() async {}

  @override
  bool get isRecording => false;

  @override
  Future<void> startRecording(String path) => throw UnsupportedError(
    'Recording is not supported for HarmonyOS yet; use harmony_screenshot',
  );

  @override
  Future<String?> stopRecording() async => null;

  @override
  Future<void> stop() async {
    markStopped();
    await _drain();
    if (!_statusController.isClosed) await _statusController.close();
  }

  Future<void> _drain() async {
    try {
      await _pending;
    } catch (_) {
      // Input already reported or swallowed.
    }
  }

  /// Reads the display size from `uitest` and records it.
  Future<void> readScreenSize() async {
    final (w, h) = await _service.screenSize(deviceId);
    width = w;
    height = h;
  }
}

/// Streams a HarmonyOS emulator started with `-streamOutput`.
///
/// The emulator publishes the newest screen frame as RGBA8888 pixels in a
/// POSIX shared-memory segment named after its hdc port; [frames] converts
/// and scales each new frame into the RGB888 file behind a
/// `SharedFrameTexture`, so no video codec is involved.
abstract interface class HarmonyEmulatorSession implements DeviceSession {
  /// Creates a session for emulator [deviceId] (`127.0.0.1:<port>`).
  factory HarmonyEmulatorSession({
    required String deviceId,
    required HarmonyDeviceService service,
  }) = _HarmonyEmulatorSession;

  /// Writes each new screen frame, scaled to fit [width]x[height] pixels,
  /// into the file at [path] and reports its size. The file must hold
  /// `width * height * 3` bytes.
  Stream<HarmonyFrame> frames({
    required String path,
    required int width,
    required int height,
  });

  /// Types [text] on the emulator.
  void typeText(String text);
}

class _HarmonyEmulatorSession extends HarmonySessionBase
    implements HarmonyEmulatorSession {
  _HarmonyEmulatorSession({required super.deviceId, required super.service});

  /// How long the emulator may take to publish its frame segment.
  static const _segmentTimeout = Duration(seconds: 30);
  static const _segmentPoll = Duration(milliseconds: 250);

  /// How often the frame counter is checked; the segment only holds the
  /// newest frame, so a slower read would skip frames, never lag.
  static const _framePoll = Duration(milliseconds: 16);

  SharedFrameSegment? _segment;
  final _frameStreams = <StreamController<HarmonyFrame>>{};

  @override
  Future<void> start() async {
    emit(const SessionConnecting());
    await resolveHdcKey();
    final deadline = DateTime.now().add(_segmentTimeout);
    SharedFrameSegment? segment;
    while (!_stopped) {
      segment = SharedFrameSegment.open(harmonyFrameSegmentName(hdcKey));
      if (segment != null) break;
      if (DateTime.now().isAfter(deadline)) {
        await fail(
          'The emulator is not publishing frames. Start it again from '
          'SimUtil (it adds the -streamOutput flag), then reopen the stream.',
        );
        return;
      }
      await Future<void>.delayed(_segmentPoll);
      if (_stopped) return;
    }
    final header = segment?.header;
    if (header == null) {
      segment?.close();
      await fail('The emulator frame segment has no frame yet.');
      return;
    }
    _segment = segment;
    width = header.width;
    height = header.height;
    emitLive();
  }

  @override
  Stream<HarmonyFrame> frames({
    required String path,
    required int width,
    required int height,
  }) {
    final controller = StreamController<HarmonyFrame>(onCancel: () {});
    _frameStreams.add(controller);
    final segment =
        _segment ?? SharedFrameSegment.open(harmonyFrameSegmentName(hdcKey));
    if (segment == null) {
      unawaited(controller.close());
      return controller.stream;
    }
    final file = RgbFrameFile.open(path, width * height * 3);
    if (file == null) {
      unawaited(controller.close());
      return controller.stream;
    }
    final rgb = file.bytes;
    late final Timer timer;
    void tick() {
      if (controller.isClosed) return;
      final frame = segment.copyLatest();
      if (frame == null) return;
      writeRgbaAsRgb(
        rgba: frame.rgba,
        sourceWidth: frame.header.width,
        sourceHeight: frame.header.height,
        rgb: rgb,
        width: width,
        height: height,
      );
      controller.add((width: width, height: height));
    }

    timer = Timer.periodic(_framePoll, (_) => tick());
    controller.onCancel = () {
      timer.cancel();
      file.close();
      _frameStreams.remove(controller);
      if (!identical(segment, _segment)) segment.close();
    };
    tick();
    return controller.stream;
  }

  @override
  Future<void> stop() async {
    for (final controller in [..._frameStreams]) {
      await controller.close();
    }
    _frameStreams.clear();
    _segment?.close();
    _segment = null;
    await super.stop();
  }
}
