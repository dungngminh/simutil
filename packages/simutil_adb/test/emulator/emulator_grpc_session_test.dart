import 'dart:async';

import 'package:grpc/grpc.dart';
import 'package:protobuf/well_known_types/google/protobuf/empty.pb.dart';
import 'package:simutil_adb/src/emulator/emulator_endpoint.dart';
import 'package:simutil_adb/src/emulator/emulator_grpc_session.dart';
import 'package:simutil_adb/src/emulator/generated/emulator_controller.pbgrpc.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_core/testing.dart';
import 'package:test/test.dart';

/// An emulator whose display answers [screenshot] in turn.
class _FakeEmulator extends EmulatorControllerServiceBase {
  _FakeEmulator(this.screenshot, {this.frames = const Stream.empty()});

  final Future<Image> Function(int call) screenshot;

  /// What `streamScreenshot` sends; the emulator's never ends.
  final Stream<Image> frames;
  var calls = 0;

  @override
  Future<Image> getScreenshot(ServiceCall call, ImageFormat request) =>
      screenshot(++calls);

  @override
  Stream<Image> streamScreenshot(ServiceCall call, ImageFormat request) =>
      frames;

  final clips = <String>[];

  @override
  Future<Empty> setClipboard(ServiceCall call, ClipData request) async {
    clips.add(request.text);
    return Empty();
  }

  /// Open like a real emulator's: a stream that ends at once races the
  /// grpc server's handler.
  @override
  Stream<ClipData> streamClipboard(ServiceCall call, Empty request) =>
      (StreamController<ClipData>()
            ..add(ClipData(text: 'current'))
            ..add(ClipData(text: 'copied')))
          .stream;

  @override
  Future<Empty> streamInputEvent(
    ServiceCall call,
    Stream<InputEvent> request,
  ) async {
    await request.drain<void>();
    return Empty();
  }
}

Image _display(int width, int height) => Image(
  format: ImageFormat(width: width, height: height),
);

void main() {
  late Server server;
  late FakeCommandExec exec;
  setUp(() => exec = FakeCommandExec((_, _) => FakeCommandExec.ok()));

  Future<EmulatorGrpcSession> sessionFor(_FakeEmulator emulator) async {
    server = Server.create(services: [emulator]);
    await server.serve(port: 0);
    addTearDown(server.shutdown);
    return EmulatorGrpcSession(
      serial: 'emulator-5554',
      endpoint: EmulatorEndpoint(port: server.port!),
      adbPath: 'adb',
      exec: exec,
    );
  }

  test('waits while the guest has not posted a frame yet', () async {
    final emulator = _FakeEmulator(
      (call) async => call <= 2
          ? throw const GrpcError.unavailable(
              'The guest has not posted new frames',
            )
          : call == 3
          ? _display(0, 0)
          : _display(1080, 2424),
    );
    final session = await sessionFor(emulator);
    addTearDown(session.stop);

    await session.start();

    expect(session.status, const SessionLive(width: 1080, height: 2424));
    expect(emulator.calls, 4);
  });

  test('fails at once on errors waiting cannot fix', () async {
    final emulator = _FakeEmulator(
      (_) async => throw const GrpcError.unauthenticated('bad token'),
    );
    final session = await sessionFor(emulator);
    final statuses = session.statusChanges.toList();

    await session.start();

    expect(await statuses, [
      const SessionConnecting(),
      const SessionFailed('gRPC: bad token'),
    ]);
    expect(emulator.calls, 1);
  });

  test(
    'clipboard: skips the state at subscribe, paste sets and pastes',
    () async {
      final emulator = _FakeEmulator((_) async => _display(1080, 2424));
      final session = await sessionFor(emulator);
      addTearDown(session.stop);

      final copies = session.clipboard.toList();
      await session.start();

      await session.paste('hé');
      expect(emulator.clips, ['hé']);
      expect(exec.calls.single.arguments, [
        '-s', 'emulator-5554', 'shell', 'input', 'keyevent', '279', //
      ]);
      await session.stop();
      expect(await copies, ['copied']);
    },
  );

  test('stop() ends a frame stream that is still running', () async {
    final frames = StreamController<Image>();
    addTearDown(frames.close);
    final emulator = _FakeEmulator(
      (_) async => _display(1080, 2424),
      frames: frames.stream,
    );
    final session = await sessionFor(emulator);
    await session.start();
    final received = Completer<void>();
    // Like the app's frame pump during a quit: nobody cancels it.
    session.frames(path: '/tmp/frames', width: 1080, height: 2424).listen((_) {
      if (!received.isCompleted) received.complete();
    }, onError: (Object _) {});
    frames.add(_display(1080, 2424));
    await received.future.timeout(const Duration(seconds: 5));

    final clock = Stopwatch()..start();
    await session.stop().timeout(const Duration(seconds: 5));
    expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
  });
}
