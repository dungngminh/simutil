import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_app/src/ui/design/design.dart';
import 'package:simutil_app/src/ui/shared/install_drop_target.dart';
import 'package:simutil_apple/simutil_apple.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_core/testing.dart';
import 'package:zentoast/zentoast.dart';

void main() {
  final a = testIosSimulator(id: 'A', name: 'iPhone A');
  final b = testIosSimulator(id: 'B', name: 'iPhone B');

  /// [target] under a toast host like the app's, plus a [hide] switch.
  Widget host(Widget? target) => MaterialApp(
    theme: simuTheme(Brightness.dark),
    home: ToastProvider.create(
      child: Stack(
        children: [
          Center(child: SizedBox(width: 200, height: 100, child: target)),
          Positioned.fill(
            child: Material(
              type: MaterialType.transparency,
              child: Overlay(
                initialEntries: [
                  OverlayEntry(
                    builder: (_) => const ToastViewer(
                      alignment: Alignment.bottomRight,
                      width: 380,
                      delay: null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );

  /// The test font's wide glyphs overflow the fixed-width toasts.
  void ignoreOverflow() {
    final report = FlutterError.onError;
    FlutterError.onError = (details) {
      if (!'${details.exception}'.contains('overflowed')) report?.call(details);
    };
    addTearDown(() => FlutterError.onError = report);
  }

  /// Drops [path] on the screen center, as `desktop_drop` reports it.
  Future<void> drop(WidgetTester tester, String path) async {
    final center = tester.getCenter(find.byType(InstallDropTarget));
    Future<void> send(String method, Object args) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'desktop_drop',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, args),
          ),
          (_) {},
        );
    await send('entered', [center.dx, center.dy]);
    await send('performOperation', [path]);
    await tester.pump();
  }

  testWidgets('a conversion installs on the device the build was dropped on', (
    tester,
  ) async {
    ignoreOverflow();
    final ios = _FakeIos(
      onInstall: (_, _) async => throw const DeviceOnlyBuildException('My.app'),
    );
    InstallDropTarget target(Device device) => InstallDropTarget(
      device: device,
      automation: ios,
      iosAutomation: ios,
      child: const SizedBox.expand(),
    );
    await tester.pumpWidget(host(target(a)));
    await drop(tester, '/tmp/My.app');
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Convert for the simulator?'), findsOneWidget);

    // The list changes while the offer is up: this row now shows B.
    await tester.pumpWidget(host(target(b)));
    // Pressed directly: the overflowing test font pushes it out of view.
    tester
        .widget<SimuButton>(
          find.widgetWithText(SimuButton, 'Convert & install'),
        )
        .onPressed!();
    await tester.pump(const Duration(milliseconds: 500));

    expect(ios.converted, ['A']);
    expect(find.text('Installed My.app'), findsOneWidget);
    // Let the success toast's hide timer run out.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('the result shows after the drop target is gone', (tester) async {
    ignoreOverflow();
    final done = Completer<void>();
    final ios = _FakeIos(onInstall: (_, _) => done.future);
    await tester.pumpWidget(
      host(
        InstallDropTarget(
          device: a,
          automation: ios,
          iosAutomation: ios,
          child: const SizedBox.expand(),
        ),
      ),
    );
    await drop(tester, '/tmp/My.app');
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Installing My.app…'), findsOneWidget);

    // The stream tile closes while the install runs.
    await tester.pumpWidget(host(null));
    done.complete();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Installed My.app'), findsOneWidget);
    // Let the success toast's hide timer run out.
    await tester.pump(const Duration(seconds: 5));
  });
}

class _FakeIos implements IosAutomation {
  _FakeIos({required this.onInstall});

  final Future<void> Function(Device device, String path) onInstall;

  final converted = <String>[];

  @override
  Future<void> install(Device device, String path) => onInstall(device, path);

  @override
  Future<void> installForSimulator(Device device, String path) async =>
      converted.add(device.id);

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
