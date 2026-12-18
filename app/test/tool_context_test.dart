import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_app/src/devices/devices_cubit.dart';
import 'package:simutil_app/src/devices/slim_mode_cubit.dart';
import 'package:simutil_app/src/maestro/maestro_runner.dart';
import 'package:simutil_app/src/mcp/tools/tool_context.dart';
import 'package:simutil_app/src/recording/grid_recorder.dart';
import 'package:simutil_app/src/settings/view_settings_cubit.dart';
import 'package:simutil_app/src/stream/streams_cubit.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_core/testing.dart';

/// Goes live as soon as it starts.
class _Session implements DeviceSession {
  _Session(this.deviceId);

  @override
  final String deviceId;

  final _statuses = StreamController<SessionStatus>.broadcast(sync: true);
  SessionStatus _status = const SessionConnecting();

  @override
  SessionStatus get status => _status;

  @override
  Stream<SessionStatus> get statusChanges => _statuses.stream;

  @override
  Future<void> start() async {
    _status = const SessionLive(width: 1, height: 2);
    _statuses.add(_status);
  }

  @override
  Future<void> stop() async {}

  @override
  bool get isRecording => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Automation implements DeviceAutomation {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _device = Device.android(
  id: 'emulator-5554',
  name: 'Pixel',
  state: DeviceState.booted,
  type: DeviceType.simulator,
);

void main() {
  late DevicesCubit devices;
  late List<StreamsCubit> cubits;

  setUp(() {
    devices = DevicesCubit(
      android: FakeDeviceService(),
      ios: FakeDeviceService(),
      loadIos: false,
    );
    cubits = [];
  });

  tearDown(() async {
    for (final c in cubits) {
      await c.close();
    }
    await devices.close();
  });

  ToolContext context(StreamsCubit streams) {
    cubits.add(streams);
    return ToolContext(
      devices: devices,
      streams: streams,
      grid: GridRecorderCubit(),
      view: ViewSettingsCubit(),
      slim: SlimModeCubit(devices: devices, streams: streams),
      adbPath: () => 'adb',
      automation: _Automation(),
      maestro: MaestroRunner(binary: 'maestro-not-installed'),
    );
  }

  test('waits for a stream someone else is still opening', () async {
    final gate = Completer<void>();
    final streams = StreamsCubit((d) async {
      await gate.future;
      return _Session(d.id);
    });
    final c = context(streams);
    // A click or a headless start opened the tile; no session yet.
    unawaited(streams.open(_device));
    await Future<void>.delayed(Duration.zero);

    final live = c.live(_device);
    gate.complete();

    expect((await live).status, isA<SessionLive>());
  });

  test('opens a stream again whose start failed', () async {
    var fail = true;
    final streams = StreamsCubit((d) async {
      if (fail) throw StateError('adb went away');
      return _Session(d.id);
    });
    final c = context(streams);
    await streams.open(_device);
    expect(streams.stateValue.entries.single.status, isA<SessionFailed>());

    fail = false;
    expect((await c.live(_device)).status, isA<SessionLive>());
  });

  test('says so when the device streams in its own window', () async {
    final streams = StreamsCubit(
      (d) async => _Session(d.id),
      openElsewhere: (_) async => true,
    );
    final c = context(streams);

    await expectLater(
      c.live(_device),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('its own window'),
        ),
      ),
    );
  });

  test('says so when the stream was closed while it opened', () async {
    final gate = Completer<void>();
    final streams = StreamsCubit((d) async {
      await gate.future;
      return _Session(d.id);
    });
    final c = context(streams);

    final live = c.live(_device);
    await Future<void>.delayed(Duration.zero);
    await streams.closeStream(_device.id);
    gate.complete();

    await expectLater(
      live,
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          contains('was closed'),
        ),
      ),
    );
  });

  test('waits for a start that replaced the pending one', () async {
    final gates = [Completer<void>(), Completer<void>()];
    var starts = 0;
    final streams = StreamsCubit((d) async {
      await gates[starts++].future;
      return _Session(d.id);
    });
    final c = context(streams);
    unawaited(streams.open(_device));
    await Future<void>.delayed(Duration.zero);

    var done = false;
    final live = c.live(_device)..whenComplete(() => done = true);
    // The user closes the connecting tile and opens it again.
    await streams.closeStream(_device.id);
    unawaited(streams.open(_device));
    gates.first.complete();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(done, isFalse);

    gates.last.complete();
    expect((await live).status, isA<SessionLive>());
  });

  test('a failing start does not stall the one that replaced it', () async {
    final gate = Completer<void>();
    var starts = 0;
    final streams = StreamsCubit((d) async {
      if (starts++ == 0) {
        await gate.future;
        throw StateError('adb went away');
      }
      return _Session(d.id);
    });
    final c = context(streams);
    unawaited(streams.open(_device));
    await Future<void>.delayed(Duration.zero);
    // Closed and opened again while the first start still runs.
    await streams.closeStream(_device.id);
    unawaited(streams.open(_device));
    gate.complete();

    expect((await c.live(_device)).status, isA<SessionLive>());
  });
}
