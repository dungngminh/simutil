import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_harmony/src/harmony_device_service.dart';
import 'package:simutil_harmony/src/session/harmony_emulator_session.dart';

/// Reads the pixel size from a JPEG's start-of-frame marker.
///
/// Returns null when [bytes] is not a JPEG with a readable frame header.
(int, int)? parseJpegSize(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xff || bytes[1] != 0xd8) return null;
  var offset = 2;
  while (offset + 9 < bytes.length) {
    if (bytes[offset] != 0xff) return null;
    final marker = bytes[offset + 1];
    offset += 2;
    if (marker == 0xd8 ||
        marker == 0xd9 ||
        (marker >= 0xd0 && marker <= 0xd7)) {
      continue;
    }
    final length = (bytes[offset] << 8) | bytes[offset + 1];
    if (length < 2) return null;
    // SOF0..SOF15, except the DHT/JPG/DAC markers in the same range.
    if (marker >= 0xc0 &&
        marker <= 0xcf &&
        marker != 0xc4 &&
        marker != 0xc8 &&
        marker != 0xcc) {
      final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
      final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
      if (width == 0 || height == 0) return null;
      return (width, height);
    }
    offset += length;
  }
  return null;
}

/// Streams a HarmonyOS phone or tablet over `hdc`.
///
/// The DevEco screen-mirroring daemon's gRPC/H.264 link is not reachable
/// from a normal `hdc` session yet (see `docs/ai/harmony-streaming.md`), so
/// this session polls the device's own JPEG screenshots through
/// `snapshot_display`. It is a preview at a few frames per second, not the
/// emulator's full-rate shared-memory stream, but input, size and frames all
/// go through the same [DeviceSession] the app already drives.
abstract interface class HarmonyDeviceSession implements DeviceSession {
  /// Creates a session for a physical HarmonyOS [deviceId].
  factory HarmonyDeviceSession({
    required String deviceId,
    required HarmonyDeviceService service,
    Duration? frameInterval,
  }) = _HarmonyDeviceSession;

  /// JPEG screenshots of the device screen, newest last.
  Stream<Uint8List> get video;

  /// Types [text] on the device.
  void typeText(String text);
}

class _HarmonyDeviceSession extends HarmonySessionBase
    implements HarmonyDeviceSession {
  _HarmonyDeviceSession({
    required super.deviceId,
    required super.service,
    Duration? frameInterval,
  }) : frameInterval = frameInterval ?? const Duration(milliseconds: 150);

  /// Pause between two screenshots; a capture round trip takes most of it.
  final Duration frameInterval;

  /// Stop after this many capture failures in a row.
  static const _maxFailures = 5;

  final _videoController = StreamController<Uint8List>.broadcast();

  /// The screenshot size, once the first JPEG arrived.
  bool _live = false;

  Future<void>? _capture;

  /// Completes on [stop] so a waiting capture loop wakes up at once.
  final _stopSignal = Completer<void>();

  @override
  Stream<Uint8List> get video => _videoController.stream;

  /// Name of the device-side screenshot, per session.
  late final String _remote =
      '/data/local/tmp/simutil-stream-'
      '${DateTime.now().microsecondsSinceEpoch}.jpeg';

  @override
  Future<void> start() async {
    emit(const SessionConnecting());
    await resolveHdcKey();
    try {
      await readScreenSize();
    } catch (_) {
      // Locked screens and old builds may not answer dumpLayout; the first
      // JPEG supplies the size instead.
    }
    if (isStopped) return;
    _capture = _captureLoop();
    if (width != null && height != null) {
      _live = true;
      emitLive();
    }
  }

  Future<void> _captureLoop() async {
    Directory? temp;
    var failures = 0;
    try {
      temp = await Directory.systemTemp.createTemp('simutil_harmony_stream');
      final local = '${temp.path}/frame.jpeg';
      while (!isStopped) {
        try {
          final shot = await service.shell(hdcKey, [
            'snapshot_display',
            '-t',
            'jpeg',
            '-f',
            _remote,
          ]);
          if (!shot.success) {
            throw StateError('snapshot_display failed: ${shot.stderr}');
          }
          await service.receiveFile(
            deviceId: hdcKey,
            remote: _remote,
            local: local,
          );
          final bytes = await File(local).readAsBytes();
          final size = parseJpegSize(bytes);
          if (size != null) {
            width = size.$1;
            height = size.$2;
          }
          if (!_live) {
            _live = true;
            emitLive();
          }
          if (!_videoController.isClosed) _videoController.add(bytes);
          failures = 0;
        } catch (error) {
          if (++failures >= _maxFailures) {
            // Report and leave; stop() would await this loop.
            emit(SessionFailed('$error'));
            return;
          }
        }
        await Future.any([
          Future<void>.delayed(frameInterval),
          _stopSignal.future,
        ]);
      }
    } finally {
      try {
        await service.shell(hdcKey, ['rm', '-f', _remote]);
      } catch (_) {
        // The device may be gone already.
      }
      await temp?.delete(recursive: true);
    }
  }

  @override
  Future<void> stop() async {
    markStopped();
    if (!_stopSignal.isCompleted) _stopSignal.complete();
    await _capture;
    await _videoController.close();
    await super.stop();
  }
}
