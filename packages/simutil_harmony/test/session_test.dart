import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_harmony/simutil_harmony.dart';
import 'package:test/test.dart';

/// A [HarmonyDeviceService] with only the calls the sessions make.
class _FakeService implements HarmonyDeviceService {
  _FakeService({this.size = (2, 2), this.jpeg});

  final (int, int) size;

  /// Written to the local file on [receiveFile] when set.
  final Uint8List? jpeg;
  final taps = <(int, int)>[];
  final swipes = <(int, int, int, int)>[];
  final keys = <String>[];
  final texts = <String>[];

  @override
  Future<String> hdcKeyFor(String deviceId) async => deviceId;

  @override
  Future<(int, int)> screenSize(String deviceId) async => size;

  @override
  Future<CommandResult> shell(String deviceId, List<String> command) async =>
      const CommandResult(stdout: '', stderr: '', exitCode: 0);

  @override
  Future<void> receiveFile({
    required String deviceId,
    required String remote,
    required String local,
  }) async {
    if (jpeg case final bytes?) await File(local).writeAsBytes(bytes);
  }

  @override
  Future<void> tap(String deviceId, int x, int y) async => taps.add((x, y));

  @override
  Future<void> swipe(
    String deviceId, {
    required int fromX,
    required int fromY,
    required int toX,
    required int toY,
  }) async => swipes.add((fromX, fromY, toX, toY));

  @override
  Future<void> keyEvent(String deviceId, String key) async => keys.add(key);

  @override
  Future<void> inputText(String deviceId, String text) async => texts.add(text);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName} is not faked');
}

void main() {
  group('parseSharedFrameHeader', () {
    Uint8List header({
      int magic = sharedFrameMagic,
      int ready = 1,
      int index = 7,
      int width = 2,
      int height = 3,
      int? payload,
    }) {
      final data = ByteData(sharedFrameHeaderSize)
        ..setUint32(0, magic, Endian.host)
        ..setUint32(4, ready, Endian.host)
        ..setUint64(8, index, Endian.host)
        ..setUint64(16, 1234, Endian.host)
        ..setUint32(24, width, Endian.host)
        ..setUint32(28, height, Endian.host)
        ..setUint32(40, payload ?? width * height * 4, Endian.host);
      return data.buffer.asUint8List();
    }

    test('reads the emulator header', () {
      expect(parseSharedFrameHeader(header()), (
        index: 7,
        timestampMicros: 1234,
        width: 2,
        height: 3,
        payloadSize: 24,
      ));
    });

    test('rejects a frame being written and foreign segments', () {
      expect(parseSharedFrameHeader(header(ready: 0)), isNull);
      expect(parseSharedFrameHeader(header(magic: 0)), isNull);
      expect(parseSharedFrameHeader(header(payload: 23)), isNull);
      expect(parseSharedFrameHeader(Uint8List(8)), isNull);
    });
  });

  group('writeRgbaAsRgb', () {
    test('drops alpha and keeps pixels in order', () {
      final rgba = Uint8List.fromList([
        1, 2, 3, 255, 4, 5, 6, 255, //
        7, 8, 9, 0, 10, 11, 12, 128,
      ]);
      final rgb = Uint8List(2 * 2 * 3);
      writeRgbaAsRgb(
        rgba: rgba,
        sourceWidth: 2,
        sourceHeight: 2,
        rgb: rgb,
        width: 2,
        height: 2,
      );
      expect(rgb, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]);
    });

    test('nearest-neighbour sampling picks the top-left pixel', () {
      final rgba = Uint8List.fromList([
        1, 2, 3, 255, 4, 5, 6, 255, //
        7, 8, 9, 255, 10, 11, 12, 255,
      ]);
      final rgb = Uint8List(3);
      writeRgbaAsRgb(
        rgba: rgba,
        sourceWidth: 2,
        sourceHeight: 2,
        rgb: rgb,
        width: 1,
        height: 1,
      );
      expect(rgb, [1, 2, 3]);
    });
  });

  group('RgbFrameFile', () {
    test('writes RGB into the existing file without truncating it', () async {
      final temp = await Directory.systemTemp.createTemp('simutil_rgb_');
      addTearDown(() => temp.delete(recursive: true));
      final file = File('${temp.path}/frames')
        ..writeAsBytesSync(List.filled(12, 0));

      final mapped = RgbFrameFile.open(file.path, 12)!;
      final rgba = Uint8List.fromList(List.filled(16, 200));
      writeRgbaAsRgb(
        rgba: rgba,
        sourceWidth: 2,
        sourceHeight: 2,
        rgb: mapped.bytes,
        width: 2,
        height: 2,
      );
      mapped.close();

      expect(await file.readAsBytes(), List.filled(12, 200));
      expect(await file.length(), 12);
    });
  });

  group('parseJpegSize', () {
    Uint8List jpeg(int width, int height) {
      final bytes = BytesBuilder()
        ..add([0xff, 0xd8])
        ..add([0xff, 0xc0, 0x00, 0x11, 0x08])
        ..add([height >> 8, height & 0xff, width >> 8, width & 0xff])
        ..add([0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0]);
      return bytes.toBytes();
    }

    test('reads the frame size', () {
      expect(parseJpegSize(jpeg(1320, 2232)), (1320, 2232));
    });

    test('rejects other data', () {
      expect(parseJpegSize(Uint8List.fromList([1, 2, 3])), isNull);
      expect(parseJpegSize(Uint8List.fromList([0xff, 0xd8])), isNull);
    });
  });

  group('harmonyFrameSegmentName', () {
    test('uses the emulator hdc port', () {
      expect(harmonyFrameSegmentName('127.0.0.1:5555'), '/emu-shm-frame-5555');
      expect(harmonyFrameSegmentName('5557'), '/emu-shm-frame-5557');
    });
  });

  group('HarmonyDeviceSession', () {
    test('streams JPEG screenshots and reports its size', () async {
      final jpeg = Uint8List.fromList([
        0xff, 0xd8, 0xff, 0xc0, 0x00, 0x11, 0x08, //
        0x00, 0x02, 0x00, 0x02, 0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      ]);
      final service = _FakeService(size: (2, 2), jpeg: jpeg);
      final session = HarmonyDeviceSession(
        deviceId: 'device',
        service: service,
        frameInterval: const Duration(milliseconds: 1),
      );
      final statuses = <SessionStatus>[];
      session.statusChanges.listen(statuses.add);
      final frames = <Uint8List>[];
      final sub = session.video.listen(frames.add);
      addTearDown(() => sub.cancel());

      await session.start();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(frames, isNotEmpty);
      expect(session.status, isA<SessionLive>());
      expect((session.status as SessionLive).width, 2);
      await session.stop();
      expect(statuses.whereType<SessionLive>(), isNotEmpty);
    });

    test('taps on release and swipes when the pointer moved', () async {
      final service = _FakeService(size: (100, 200));
      final session = HarmonyDeviceSession(
        deviceId: 'device',
        service: service,
        frameInterval: const Duration(seconds: 10),
      );
      await session.start();

      session
        ..touch(TouchPhase.down, 0.1, 0.2)
        ..touch(TouchPhase.up, 0.1, 0.2)
        ..touch(TouchPhase.down, 0.1, 0.2)
        ..touch(TouchPhase.move, 0.5, 0.6)
        ..touch(TouchPhase.up, 0.5, 0.6)
        ..press(DeviceButton.back)
        ..typeText('hi');
      await pumpEventQueue();

      expect(service.taps, [(10, 40)]);
      expect(service.swipes, [(10, 40, 50, 120)]);
      expect(service.keys, ['back']);
      expect(service.texts, ['hi']);
      await session.stop();
    });

    test('recording is not supported', () {
      final session = HarmonyDeviceSession(
        deviceId: 'device',
        service: _FakeService(),
      );
      expect(session.isRecording, isFalse);
      expect(
        () => session.startRecording('/tmp/x.mp4'),
        throwsUnsupportedError,
      );
    });
  });
}
