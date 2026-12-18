import 'dart:async';
import 'dart:io';

import 'package:grpc/grpc.dart';
import 'package:protobuf/well_known_types/google/protobuf/empty.pb.dart';
import 'package:simutil_adb/src/emulator/emulator_endpoint.dart';
import 'package:simutil_adb/src/emulator/emulator_input.dart';
import 'package:simutil_adb/src/emulator/generated/emulator_controller.pbgrpc.dart';
import 'package:simutil_adb/src/ffmpeg.dart';
import 'package:simutil_core/simutil_core.dart';

/// One frame [EmulatorGrpcSession.frames] wrote: [width]x[height] packed
/// RGB888 pixels at the start of the shared file.
typedef EmulatorFrame = ({int width, int height});

/// Streams and controls an Android emulator over its own gRPC API, the way
/// Android Studio's embedded emulator does: raw frames through a shared file
/// (no video codec in the guest), input through `streamInputEvent` and the
/// clipboard through `setClipboard` / `streamClipboard`.
abstract interface class EmulatorGrpcSession
    implements DeviceSession, DeviceClipboard {
  /// Creates a session for emulator [serial] served at [endpoint]; call
  /// [start] to connect. [adbPath] and [exec] run `adb emu` for recording.
  factory EmulatorGrpcSession({
    required String serial,
    required EmulatorEndpoint endpoint,
    required String adbPath,
    required CommandExec exec,
  }) = _EmulatorGrpcSession;

  /// Writes each new screen frame, scaled to fit [width]x[height] pixels
  /// (capped at the display size), into the file at [path] and reports its
  /// size. The file must hold `width * height * 3` bytes; the emulator maps
  /// it itself. Listen again with a new size to resize.
  Stream<EmulatorFrame> frames({
    required String path,
    required int width,
    required int height,
  });

  /// Types [text]; characters outside printable ASCII are dropped.
  void typeText(String text);

  /// Presses and releases [key], a W3C `KeyboardEvent.key` value
  /// (`Enter`, `Backspace`, `ArrowUp`…).
  void pressKey(String key);
}

class _EmulatorGrpcSession with DeviceClipboard implements EmulatorGrpcSession {
  _EmulatorGrpcSession({
    required this.serial,
    required EmulatorEndpoint endpoint,
    required this.adbPath,
    required CommandExec exec,
  }) : _exec = exec,
       _channel = ClientChannel(
         InternetAddress.loopbackIPv4,
         port: endpoint.port,
         options: const ChannelOptions(
           credentials: ChannelCredentials.insecure(),
         ),
       ),
       _metadata = {
         if (endpoint.token case final token?) 'authorization': 'Bearer $token',
       };

  final String serial;
  final String adbPath;
  final CommandExec _exec;
  final ClientChannel _channel;
  final Map<String, String> _metadata;
  late final _client = EmulatorControllerClient(
    _channel,
    options: CallOptions(metadata: _metadata),
  );

  final _statusController = StreamController<SessionStatus>.broadcast();
  SessionStatus _status = const SessionConnecting();
  StreamController<InputEvent>? _input;
  StreamSubscription<ClipData>? _clipboardWatch;
  bool _stopped = false;

  /// Display size in its natural orientation, and the current rotation.
  int? _width;
  int? _height;
  var _rotation = Rotation_SkinRotation.PORTRAIT;
  String? _recordingPath;

  @override
  String get deviceId => serial;

  @override
  List<DeviceButton> get buttons => const [
    DeviceButton.back,
    DeviceButton.home,
    DeviceButton.recents,
  ];

  @override
  SessionStatus get status => _status;

  @override
  Stream<SessionStatus> get statusChanges => _statusController.stream;

  void _emit(SessionStatus status) {
    if (_stopped && status is! SessionFailed) return;
    _status = status;
    if (!_statusController.isClosed) _statusController.add(status);
  }

  @override
  Future<void> start() async {
    _emit(const SessionConnecting());
    try {
      await _readDisplay();
      if (_stopped) return;
      _input = StreamController<InputEvent>();
      unawaited(
        _client
            .streamInputEvent(_input!.stream)
            .then<void>(
              (_) {},
              onError: (Object e) {
                if (!_stopped) {
                  _emit(const SessionFailed('Emulator disconnected'));
                }
              },
            ),
      );
      // The stream opens with the clipboard as it is, which is no copy. An
      // emulator without the call leaves the clipboard unshared.
      _clipboardWatch = _client
          .streamClipboard(Empty())
          .skip(1)
          .listen((clip) => reportCopy(clip.text), onError: (Object _) {});
      _emitLive();
    } catch (e) {
      // Emit before stop(): it closes the status stream.
      _emit(SessionFailed(e is GrpcError ? 'gRPC: ${e.message}' : '$e'));
      await stop();
    }
  }

  /// A cold boot can take minutes before the display shows anything.
  static const _bootTimeout = Duration(minutes: 3);

  /// Reads the display size from a full-size screenshot (an oversized
  /// request is capped at the display); 0x0 until the display is on.
  ///
  /// adb reports an emulator before Android draws its first frame; until
  /// then the emulator answers with an error ("The guest has not posted
  /// new frames") instead of an empty image. Both mean "not yet": keep
  /// asking until [_bootTimeout], then report the last error.
  Future<void> _readDisplay() async {
    final deadline = DateTime.now().add(_bootTimeout);
    GrpcError? lastError;
    while (!_stopped) {
      try {
        final image = await _client.getScreenshot(
          ImageFormat(
            format: ImageFormat_ImgFormat.RGB888,
            width: 1 << 16,
            height: 1 << 16,
          ),
          options: CallOptions(timeout: const Duration(seconds: 10)),
        );
        final format = image.format;
        if (format.width > 0 && format.height > 0) {
          _rotation = format.rotation.rotation;
          final swap = _sideways(_rotation);
          _width = swap ? format.height : format.width;
          _height = swap ? format.width : format.height;
          return;
        }
      } on GrpcError catch (e) {
        if (!_retryable(e)) rethrow;
        lastError = e;
      }
      if (DateTime.now().isAfter(deadline)) {
        throw lastError ?? StateError('emulator display did not turn on');
      }
      await Future<void>.delayed(_displayPollInterval);
    }
  }

  /// Pause between display checks while the emulator boots.
  static const _displayPollInterval = Duration(milliseconds: 500);

  /// Errors that waiting can fix; a wrong token or an unsupported call
  /// cannot.
  static bool _retryable(GrpcError e) => switch (e.code) {
    StatusCode.unauthenticated ||
    StatusCode.permissionDenied ||
    StatusCode.unimplemented ||
    StatusCode.invalidArgument => false,
    _ => true,
  };

  static bool _sideways(Rotation_SkinRotation rotation) =>
      rotation == Rotation_SkinRotation.LANDSCAPE ||
      rotation == Rotation_SkinRotation.REVERSE_LANDSCAPE;

  void _emitLive() {
    final (width, height) = (_width, _height);
    if (width == null || height == null || _input == null) return;
    final swap = _sideways(_rotation);
    _emit(
      SessionLive(width: swap ? height : width, height: swap ? width : height),
    );
  }

  @override
  Stream<EmulatorFrame> frames({
    required String path,
    required int width,
    required int height,
  }) => _client
      .streamScreenshot(
        ImageFormat(
          format: ImageFormat_ImgFormat.RGB888,
          width: width,
          height: height,
          transport: ImageTransport(
            channel: ImageTransport_TransportChannel.MMAP,
            handle: Uri.file(path).toString(),
          ),
        ),
      )
      .where((image) => image.format.width > 0 && image.format.height > 0)
      .map((image) {
        final rotation = image.format.rotation.rotation;
        if (rotation != _rotation) {
          _rotation = rotation;
          _emitLive();
        }
        return (width: image.format.width, height: image.format.height);
      });

  @override
  void touch(TouchPhase phase, double x, double y) {
    final (width, height) = (_width, _height);
    if (width == null || height == null) return;
    _send(
      EmulatorInput.touch(
        phase,
        x,
        y,
        width: width,
        height: height,
        rotation: _rotation,
      ),
    );
  }

  @override
  void press(DeviceButton button) =>
      _send(EmulatorInput.key(EmulatorInput.buttonKey(button)));

  @override
  void typeText(String text) => _send(EmulatorInput.text(text));

  @override
  void pressKey(String key) => _send(EmulatorInput.key(key));

  @override
  Future<void> copy() => _keyevent(_keyCopy);

  @override
  Future<void> selectAll() async =>
      EmulatorInput.withControl('a').forEach(_send);

  @override
  Future<void> paste(String text) async {
    await _client.setClipboard(ClipData(text: text));
    await _keyevent(_keyPaste);
  }

  /// `AKEYCODE_COPY` / `AKEYCODE_PASTE`: the gRPC keyboard takes W3C key
  /// values, which have no copy or paste key.
  static const _keyCopy = 278;
  static const _keyPaste = 279;

  Future<void> _keyevent(int keycode) => _exec.run(
    adbPath,
    arguments: ['-s', serial, 'shell', 'input', 'keyevent', '$keycode'],
    timeout: const Duration(seconds: 10),
    priority: CommandPriority.interactive,
  );

  void _send(InputEvent event) {
    final input = _input;
    if (input != null && !input.isClosed) input.add(event);
  }

  @override
  Future<void> repairInput() async {}

  @override
  bool get isRecording => _recordingPath != null;

  /// The emulator records its display itself (VP9 `.webm`, host-side); on
  /// stop it is converted to [path] with ffmpeg when available.
  @override
  Future<void> startRecording(String path) async {
    if (_recordingPath != null) return;
    final result = await _emu([
      'screenrecord',
      'start',
      '--time-limit',
      '14400',
      '$path.webm',
    ]);
    // `adb emu` exits 0 even when the console says KO.
    if (!result.success || result.stdout.contains('KO')) {
      throw StateError('Recording failed: ${result.stdout.trim()}');
    }
    _recordingPath = path;
  }

  /// The stop in progress: a second [stopRecording] (closing the stream
  /// while the record button's stop runs) joins it instead of stopping
  /// and converting the same file again.
  Future<String?>? _stoppingRecording;

  /// Throws a [StateError] when the emulator does not confirm the stop: it
  /// may still be recording, so the recording stays active (and the
  /// `.webm` untouched) for the caller to retry.
  @override
  Future<String?> stopRecording() => _stoppingRecording ??= _stopRecording()
      .whenComplete(() => _stoppingRecording = null);

  Future<String?> _stopRecording() async {
    final path = _recordingPath;
    if (path == null) return null;
    final String? failure;
    try {
      final stopped = await _emu(['screenrecord', 'stop']);
      failure = !stopped.success || stopped.stdout.contains('KO')
          ? (stopped.stdout + stopped.stderr).trim()
          : null;
    } catch (e) {
      throw StateError('Recording did not stop: $e');
    }
    if (failure != null) throw StateError('Recording did not stop: $failure');
    _recordingPath = null;
    final converted = await runFfmpeg(_exec, [
      '-y',
      '-loglevel',
      'error',
      '-i',
      '$path.webm',
      '-vf',
      'pad=ceil(iw/2)*2:ceil(ih/2)*2',
      ...h264EncoderArgs,
      '-pix_fmt',
      'yuv420p',
      path,
    ], timeout: const Duration(minutes: 10));
    if (!converted) return '$path.webm';
    await File('$path.webm').delete();
    return path;
  }

  /// `adb emu` waits on the emulator console, which a hung emulator never
  /// answers.
  Future<CommandResult> _emu(List<String> args) => _exec.run(
    adbPath,
    arguments: ['-s', serial, 'emu', ...args],
    timeout: const Duration(seconds: 15),
    priority: CommandPriority.interactive,
  );

  @override
  Future<void> stop() async {
    if (_stopped) return;
    try {
      await stopRecording();
    } on StateError {
      // The session goes away anyway; the emulator keeps the `.webm`.
    }
    _stopped = true;
    unawaited(_input?.close());
    // terminate(), not shutdown(): the clipboard call never ends on its
    // own, and shutdown() waits for every call to end.
    await _clipboardWatch?.cancel();
    await _channel.terminate();
    await closeClipboard();
    await _statusController.close();
  }
}
