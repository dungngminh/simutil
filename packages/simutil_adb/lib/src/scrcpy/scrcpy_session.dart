import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:simutil_adb/src/ffmpeg.dart';
import 'package:simutil_adb/src/scrcpy/scrcpy_install.dart';
import 'package:simutil_adb/src/scrcpy/scrcpy_protocol.dart';
import 'package:simutil_adb/src/scrcpy/scrcpy_video_worker.dart';
import 'package:simutil_core/simutil_core.dart';

/// Streams and controls an Android device with the user's scrcpy server.
///
/// Video is read on a worker isolate and fed to native decoders
/// ([attachDecoder]) or exposed as H.264 access units on [video]; touches
/// keys and the clipboard go over the scrcpy control socket.
abstract interface class ScrcpySession
    implements DeviceSession, DeviceClipboard {
  /// Creates a session for adb [serial]; call [start] to connect.
  factory ScrcpySession({
    required String serial,
    required String adbPath,
    required ScrcpyInstall install,
    required CommandExec exec,
    int maxSize,
    int videoBitRate,
    int maxFps,
    bool showTouches,
    bool stayAwake,
    bool turnScreenOff,
    bool powerOffOnClose,
  }) = _ScrcpySession;

  /// H.264 Annex-B access units, key frames prefixed with SPS/PPS. Each
  /// listener starts at a fresh key frame.
  Stream<Uint8List> get video;

  /// Feeds the video, from a fresh key frame, straight to a native decoder
  /// on the worker isolate: [decode] is the address of
  /// `int32_t decode(int64_t id, const uint8_t* bytes, int64_t count)`,
  /// called with [id]; a non-zero return requests a key frame.
  void attachDecoder(int decode, int id);

  /// Stops feeding decoder [id].
  void detachDecoder(int id);

  /// Types [text] on the device (scrcpy `INJECT_TEXT`); characters the
  /// device keyboard map cannot produce are dropped by the server.
  void typeText(String text);

  /// Presses and releases Android [keycode] (`AKEYCODE_*`) with [metaState].
  void pressKey(int keycode, {int metaState = 0});

  /// Asks the device for a fresh key frame (e.g. after a decoder dropped
  /// frames); at most once a second, since it restarts the encoder.
  void requestKeyFrame();
}

class _ScrcpySession with DeviceClipboard implements ScrcpySession {
  _ScrcpySession({
    required this.serial,
    required this.adbPath,
    required this.install,
    required CommandExec exec,
    this.maxSize = 1280,
    this.videoBitRate = 8000000,
    this.maxFps = 60,
    this.showTouches = false,
    this.stayAwake = true,
    this.turnScreenOff = false,
    this.powerOffOnClose = false,
  }) : _exec = exec;

  final String serial;
  final String adbPath;
  final ScrcpyInstall install;
  final int maxSize;
  final int videoBitRate;
  final int maxFps;

  /// Device setting "Show taps" while streaming.
  final bool showTouches;

  /// Keeps the device awake while plugged in and streaming.
  final bool stayAwake;

  /// Turns the device's own display off once connected; the stream keeps
  /// going.
  final bool turnScreenOff;

  /// Turns the device off (screen off) when the stream closes.
  final bool powerOffOnClose;
  final CommandExec _exec;

  static const _remoteJar = '/data/local/tmp/scrcpy-server.jar';

  final _statusController = StreamController<SessionStatus>.broadcast();

  /// Set once the video worker reports the stream's end.
  bool _videoEnded = false;

  /// Completes on [stop], cancelling a video handshake still in progress.
  final _stopRequested = Completer<void>();
  late final _frames = StreamController<(Uint8List, bool)>.broadcast(
    onListen: () => _video?.forward(true),
    onCancel: () => _video?.forward(false),
  );
  SessionStatus _status = const SessionConnecting();
  Process? _server;
  ScrcpyVideoWorker? _video;
  Socket? _controlSocket;
  int? _forwardPort;
  int? _width;
  int? _height;
  String? _recordingPath;
  bool _stopped = false;

  /// The server's output, quoted when it never starts listening.
  final _serverLog = StringBuffer();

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

  @override
  Stream<Uint8List> get video => Stream.multi((listener) {
    var synced = false;
    final sub = _frames.stream.listen((frame) {
      final (data, keyFrame) = frame;
      synced |= keyFrame;
      if (synced) listener.addSync(data);
    }, onDone: listener.closeSync);
    listener.onCancel = sub.cancel;
    _controlSocket?.add(ScrcpyProtocol.resetVideo());
  });

  @override
  void attachDecoder(int decode, int id) {
    _video?.attach(decode, id);
    _controlSocket?.add(ScrcpyProtocol.resetVideo());
  }

  @override
  void detachDecoder(int id) => _video?.detach(id);

  static const _keyFrameInterval = Duration(seconds: 1);
  DateTime? _keyFrameRequested;
  Timer? _keyFrameTimer;

  /// Requests inside the rate limit are deferred to its end (one pending at
  /// most), not dropped: a dropped request would leave the decoder waiting
  /// for the next periodic key frame, up to 1 s.
  @override
  void requestKeyFrame() {
    if (_keyFrameTimer != null || _stopped) return;
    final wait = switch (_keyFrameRequested) {
      final last? => _keyFrameInterval - DateTime.now().difference(last),
      null => Duration.zero,
    };
    if (wait <= Duration.zero) return _sendKeyFrameRequest();
    _keyFrameTimer = Timer(wait, () {
      _keyFrameTimer = null;
      _sendKeyFrameRequest();
    });
  }

  void _sendKeyFrameRequest() {
    if (_stopped) return;
    _keyFrameRequested = DateTime.now();
    _controlSocket?.add(ScrcpyProtocol.resetVideo());
  }

  void _emit(SessionStatus status) {
    if (_stopped && status is! SessionFailed) return;
    _status = status;
    if (!_statusController.isClosed) _statusController.add(status);
  }

  @override
  Future<void> start() async {
    final done = _startDone = Completer<void>();
    _emit(const SessionConnecting());
    try {
      await _startServer();
      if (!_stopped) await _connect();
    } catch (e) {
      // Emit before stopping: it closes the status stream.
      _emit(SessionFailed('$e'));
      await _shutDown();
    } finally {
      // stop() during the start only released what existed by then.
      if (_stopped) await _release();
      done.complete();
    }
  }

  /// Completes when the running [start] is done, including releasing what
  /// it created after a [stop].
  Completer<void>? _startDone;

  /// How long [stop] waits for a running [start] to release what it is
  /// still creating (an `adb forward`, the server's `adb shell`).
  static const _startSettle = Duration(seconds: 3);

  /// Polls `sys.boot_completed` with short commands, so a booting device
  /// does not hold a [CommandExec] slot for minutes and [stop] ends the
  /// wait.
  Future<void> _waitForBoot() async {
    final deadline = DateTime.now().add(_bootTimeout);
    while (!_stopped) {
      final boot = await _adb([
        'shell',
        'getprop',
        'sys.boot_completed',
      ], timeout: _bootPollTimeout);
      if (!boot.success) {
        throw StateError(
          'device did not finish booting: ${boot.stderr.trim()}',
        );
      }
      if (boot.stdout.trim() == '1') return;
      if (DateTime.now().isAfter(deadline)) {
        throw StateError(
          'device did not finish booting within '
          '${_bootTimeout.inMinutes} min',
        );
      }
      await Future<void>.delayed(_bootPollInterval);
    }
  }

  Future<void> _startServer() async {
    // adb lists an emulator while Android is still booting; the server needs
    // system services (its cleanup thread crashes on a null ActivityManager).
    await _waitForBoot();
    if (_stopped) return;
    final push = await _adb(['push', install.serverPath, _remoteJar]);
    if (!push.success) {
      throw StateError('adb push failed: ${push.stderr.trim()}');
    }

    final scid = Random().nextInt(0x7fffffff);
    final socketName = 'scrcpy_${scid.toRadixString(16).padLeft(8, '0')}';
    final forward = await _adb([
      'forward',
      'tcp:0',
      'localabstract:$socketName',
    ]);
    _forwardPort = int.tryParse(forward.stdout.trim());
    if (!forward.success || _forwardPort == null) {
      throw StateError('adb forward failed: ${forward.stderr.trim()}');
    }
    if (_stopped) return;

    _server = await Process.start(adbPath, [
      '-s',
      serial,
      'shell',
      'CLASSPATH=$_remoteJar',
      'app_process',
      '/',
      'com.genymobile.scrcpy.Server',
      install.version,
      'scid=${scid.toRadixString(16)}',
      'log_level=warn',
      'tunnel_forward=true',
      'audio=false',
      'control=true',
      'send_device_meta=false',
      'max_size=$maxSize',
      'video_bit_rate=$videoBitRate',
      'max_fps=$maxFps',
      // A key frame every second (scrcpy's default is 10 s), so a decoder
      // that dropped frames or a late view recovers without a reset.
      'video_codec_options=i-frame-interval:int=1',
      'stay_awake=$stayAwake',
      'show_touches=$showTouches',
      'power_off_on_close=$powerOffOnClose',
    ]);
    // The server only exits when stopped or when the device goes away
    // (unplugged, adb disconnected); the video socket may not notice.
    unawaited(
      _server!.exitCode.then((_) {
        if (!_stopped && _status is SessionLive) {
          _emit(const SessionFailed('Device disconnected'));
        }
      }),
    );
    // ponytail: unbounded, but log_level=warn keeps it to a few lines.
    for (final out in [_server!.stdout, _server!.stderr]) {
      out.transform(utf8.decoder).listen(_serverLog.write, onError: (_) {});
    }
  }

  /// Video first (the server accepts it first), then control; the session
  /// is live once both are up and the first session header arrived.
  Future<void> _connect() async {
    final ScrcpyVideoWorker video;
    try {
      video = await _connectVideo();
    } on StateError catch (e) {
      // The server crashed or refused to start (e.g. a version mismatch):
      // its own message says why.
      final log = _serverLog.toString().trim();
      throw StateError(log.isEmpty ? e.message : '${e.message}: $log');
    }
    if (_stopped) return video.stop();
    _video = video;
    if (_frames.hasListener) video.forward(true);
    _controlSocket =
        await Socket.connect(InternetAddress.loopbackIPv4, _forwardPort!)
          ..setOption(SocketOption.tcpNoDelay, true);
    if (_stopped) return;
    final deviceMessages = ScrcpyDeviceParser();
    _controlSocket!.listen((bytes) {
      for (final text in deviceMessages.add(bytes)) {
        reportCopy(text);
      }
    }, onError: (Object _) {});
    if (turnScreenOff) _controlSocket!.add(ScrcpyProtocol.displayPower(false));
    _emitLive();
  }

  Future<ScrcpyVideoWorker> _connectVideo() => ScrcpyVideoWorker.connect(
    _forwardPort!,
    onSize: (width, height) {
      _width = width;
      _height = height;
      _emitLive();
    },
    onFrame: (frame, keyFrame) {
      if (!_frames.isClosed) _frames.add((frame, keyFrame));
    },
    onKeyFrameNeeded: requestKeyFrame,
    onEnded: () {
      _videoEnded = true;
      if (_stopped) return;
      final wasLive = _status is SessionLive;
      _emit(const SessionFailed('Stream ended'));
      // Only a failed live stream gets closed by its owner; one that never
      // went live would keep its server and forward until then.
      if (!wasLive) unawaited(stop());
    },
    cancel: _stopRequested.future,
  );

  /// Live only with a control socket, so a view's key-frame request on
  /// subscribing is not lost.
  void _emitLive() {
    // The video may end before the control socket connects; a later
    // live status would hide that failure.
    if (_videoEnded) return;
    final (width, height) = (_width, _height);
    if (width == null || height == null || _controlSocket == null) return;
    _emit(SessionLive(width: width, height: height));
  }

  @override
  void touch(TouchPhase phase, double x, double y) {
    final (width, height) = (_width, _height);
    if (width == null || height == null) return;
    _controlSocket?.add(
      ScrcpyProtocol.touch(
        action: switch (phase) {
          TouchPhase.down => 0,
          TouchPhase.up => 1,
          TouchPhase.move => 2,
        },
        x: (x.clamp(0, 1) * width).round(),
        y: (y.clamp(0, 1) * height).round(),
        width: width,
        height: height,
      ),
    );
  }

  @override
  void press(DeviceButton button) {
    final keycode = switch (button) {
      DeviceButton.back => ScrcpyProtocol.keyBack,
      DeviceButton.home => ScrcpyProtocol.keyHome,
      DeviceButton.recents => ScrcpyProtocol.keyAppSwitch,
      DeviceButton.lock => ScrcpyProtocol.keyPower,
      DeviceButton.volumeUp => ScrcpyProtocol.keyVolumeUp,
      DeviceButton.volumeDown => ScrcpyProtocol.keyVolumeDown,
    };
    _controlSocket
      ?..add(ScrcpyProtocol.keycode(0, keycode))
      ..add(ScrcpyProtocol.keycode(1, keycode));
  }

  @override
  void typeText(String text) => _controlSocket?.add(ScrcpyProtocol.text(text));

  @override
  void pressKey(int keycode, {int metaState = 0}) => _controlSocket
    ?..add(ScrcpyProtocol.keycode(0, keycode, metaState: metaState))
    ..add(ScrcpyProtocol.keycode(1, keycode, metaState: metaState));

  @override
  Future<void> copy() async => _controlSocket?.add(ScrcpyProtocol.copy());

  @override
  Future<void> selectAll() async =>
      pressKey(ScrcpyProtocol.keyA, metaState: ScrcpyProtocol.metaCtrl);

  @override
  Future<void> paste(String text) async =>
      _controlSocket?.add(ScrcpyProtocol.setClipboard(text, paste: true));

  @override
  Future<void> repairInput() async {}

  @override
  bool get isRecording => _recordingPath != null;

  /// Writes the TS feed (from a fresh key frame) to a temp file; on stop
  /// it is remuxed to [path] with ffmpeg when available, else kept as `.ts`.
  @override
  Future<void> startRecording(String path) async {
    final video = _video;
    if (_recordingPath != null || video == null) return;
    _recordingPath = path;
    await video.record('$path.ts');
    _controlSocket?.add(ScrcpyProtocol.resetVideo());
  }

  @override
  Future<String?> stopRecording() async {
    final path = _recordingPath;
    _recordingPath = null;
    if (path == null) return null;
    await _video?.record(null);
    final remuxed = await runFfmpeg(_exec, [
      '-y',
      '-loglevel',
      'error',
      '-i',
      '$path.ts',
      '-c',
      'copy',
      path,
    ]);
    if (!remuxed) return '$path.ts';
    await File('$path.ts').delete();
    return path;
  }

  @override
  Future<void> stop() async {
    await _shutDown();
    // A start in flight may still be creating the forward or the server
    // process; it releases them once it sees the stop. Wait for that, so
    // nothing outlives stop() (an app quitting right after it).
    await _startDone?.future.timeout(_startSettle, onTimeout: () {});
  }

  Future<void> _shutDown() async {
    if (_stopped) return;
    if (!_stopRequested.isCompleted) _stopRequested.complete();
    await stopRecording();
    _stopped = true;
    _keyFrameTimer?.cancel();
    await _release();
    await _frames.close();
    await closeClipboard();
    await _statusController.close();
  }

  /// Ends the worker, sockets, server and forward that exist so far; safe
  /// to call again for ones a still-running [start] created after [stop].
  Future<void> _release() async {
    final video = _video;
    _video = null;
    // Wait for the worker to free its socket and native buffer, so no
    // decoder call happens after stop().
    await video?.stop().timeout(const Duration(seconds: 2), onTimeout: () {});
    _controlSocket?.destroy();
    _controlSocket = null;
    _server?.kill();
    _server = null;
    final port = _forwardPort;
    _forwardPort = null;
    if (port != null) {
      try {
        await _adb(['forward', '--remove', 'tcp:$port']);
      } catch (_) {}
    }
  }

  /// A cold boot can take minutes after adb first sees the emulator.
  static const _bootTimeout = Duration(minutes: 3);

  /// One `getprop` while waiting for the boot.
  static const _bootPollTimeout = Duration(seconds: 10);

  /// Pause between boot checks.
  static const _bootPollInterval = Duration(seconds: 1);

  Future<CommandResult> _adb(
    List<String> args, {
    Duration timeout = const Duration(seconds: 30),
  }) => _exec.run(
    adbPath,
    arguments: ['-s', serial, ...args],
    timeout: timeout,
    priority: CommandPriority.interactive,
  );
}
