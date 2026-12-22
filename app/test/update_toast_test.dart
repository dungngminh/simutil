import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_app/src/di.dart';
import 'package:simutil_app/src/recording/saved_recordings.dart';
import 'package:simutil_app/src/ui/design/design.dart';
import 'package:simutil_app/src/ui/toasts/update_toast.dart';
import 'package:simutil_app/src/update/app_installer.dart';
import 'package:simutil_app/src/update/app_update_cubit.dart';
import 'package:simutil_core/testing.dart';
import 'package:zentoast/zentoast.dart';

void main() {
  const update = AppUpdate(version: '9.9.9', url: 'https://example.test');
  late _FakeInstaller installer;

  setUp(() {
    installer = _FakeInstaller();
    getIt
      ..registerSingleton<AppInstaller>(installer)
      ..registerSingleton(AppUpdateCubit(currentVersion: '0.8.0'))
      ..registerSingleton(
        SavedRecordings(FakeCommandExec((_, _) => FakeCommandExec.ok(''))),
      );
  });
  tearDown(getIt.reset);

  testWidgets('a second Update click while one installs starts no other', (
    tester,
  ) async {
    // The test font's wide glyphs overflow the fixed-width toasts.
    final report = FlutterError.onError;
    FlutterError.onError = (details) {
      if (!'${details.exception}'.contains('overflowed')) report?.call(details);
    };
    addTearDown(() => FlutterError.onError = report);

    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        theme: simuTheme(Brightness.dark),
        home: ToastProvider.create(
          child: Stack(
            children: [
              Builder(
                builder: (c) {
                  context = c;
                  return const SizedBox.expand();
                },
              ),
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
      ),
    );

    // Two offers are up, e.g. the startup toast and the sidebar button's.
    showUpdateToast(context, update);
    showUpdateToast(context, update);
    await tester.pump(const Duration(milliseconds: 500));
    void pressUpdate() => tester
        .widget<SimuButton>(
          find.widgetWithText(SimuButton, 'Update & restart').first,
        )
        .onPressed!();

    pressUpdate();
    await tester.pump(const Duration(milliseconds: 500));
    pressUpdate();
    await tester.pump(const Duration(milliseconds: 500));

    expect(installer.calls, 1);
    expect(find.text('SimUtil is already updating'), findsOneWidget);

    // Once that update failed, a new one may start.
    installer.running!.completeError(StateError('offline'));
    await tester.pump(const Duration(milliseconds: 500));
    showUpdateToast(context, update);
    await tester.pump(const Duration(milliseconds: 500));
    pressUpdate();
    await tester.pump(const Duration(milliseconds: 500));
    expect(installer.calls, 2);

    installer.running!.complete();
    await tester.pump(const Duration(seconds: 10));
  });
}

class _FakeInstaller implements AppInstaller {
  var calls = 0;
  Completer<void>? running;

  @override
  UpdateChannel get channel => UpdateChannel.dmg;

  @override
  Future<void> install(
    AppUpdate update, {
    void Function(UpdateProgress)? onProgress,
  }) {
    calls++;
    return (running = Completer<void>()).future;
  }
}
