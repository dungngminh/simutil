import 'package:bloc_signals_flutter/bloc_signals_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_app/src/settings/device_settings_cubit.dart';
import 'package:simutil_app/src/settings/view_settings_cubit.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_app/src/stream/streams_state.dart';
import 'package:simutil_app/src/ui/shared/stream_tile_body.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_core/testing.dart';

const _channel = MethodChannel('simutil/ios_stream');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('a turned simulator takes touches in framebuffer space', (
    tester,
  ) async {
    final touches = <Map<Object?, Object?>>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      switch (call.method) {
        case 'start':
          return {'textureId': 1, 'width': 100, 'height': 200};
        case 'touch':
          touches.add(call.arguments as Map<Object?, Object?>);
      }
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        _channel,
        null,
      ),
    );

    final session = IosSimSession(
      'SIM-1',
      exec: FakeCommandExec((_, _) => FakeCommandExec.ok()),
    );
    await session.start();
    // A landscape app: the framebuffer stays portrait, turned a quarter
    // turn clockwise to show it upright.
    session.quarterTurns.value = 1;

    await tester.pumpWidget(
      // The body reads the frame settings.
      MultiBlocSignalProvider(
        providers: [
          BlocSignalProvider<ViewSettingsCubit>(
            create: (_) => ViewSettingsCubit(),
          ),
          BlocSignalProvider<DeviceSettingsCubit>(
            create: (_) => DeviceSettingsCubit(),
          ),
        ],
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: StreamTileBody(
              entry: StreamEntry(
                device: const Device(
                  id: 'SIM-1',
                  name: 'iPhone',
                  os: DeviceOs.ios,
                  platform: 'iOS 27.0',
                  state: DeviceState.booted,
                  type: DeviceType.simulator,
                ),
                status: session.status,
              ),
              session: session,
              maxVideoHeight: 400,
              showFrame: false,
              placeholder: (_) => const SizedBox(),
              banner: (_) => const SizedBox(),
            ),
          ),
        ),
      ),
    );

    final shown = tester.getRect(find.byType(RotatedBox));
    expect(shown.width, greaterThan(shown.height), reason: 'shown wide');
    // Near the shown top-left corner: on the portrait framebuffer that is
    // the bottom-left (x = shown y, y = 1 - shown x).
    await tester.tapAt(
      shown.topLeft + Offset(shown.width * .1, shown.height * .2),
    );

    expect(touches.first['phase'], 'down');
    expect(touches.first['x'] as double, closeTo(0.2, 0.01));
    expect(touches.first['y'] as double, closeTo(0.9, 0.01));
  });
}
