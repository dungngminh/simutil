import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_adb/simutil_adb.dart';
import 'package:simutil_app/src/di.dart';
import 'package:simutil_app/src/ui/connect/connect_dialog.dart';
import 'package:simutil_app/src/ui/connect/qr_tab.dart';
import 'package:simutil_app/src/ui/connect/qr_view.dart';
import 'package:simutil_app/src/ui/design/design.dart';

class _Discovery implements WifiDiscoveryService {
  @override
  Stream<WifiPairingDevice> watchPairingDevices() => const Stream.empty();

  @override
  Stream<WifiPairingDevice> watchConnectDevices() => const Stream.empty();
}

class _Adb implements AndroidDeviceService {
  /// Completes the running `adb pair`.
  Completer<AdbConnectResult>? pairing;

  @override
  Future<AdbConnectResult> pairDevice(String host, String pairingCode) =>
      (pairing = Completer()).future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _Adb adb;
  setUp(() {
    adb = _Adb();
    getIt
      ..registerSingleton<WifiDiscoveryService>(_Discovery())
      ..registerSingleton(AdbWirelessPairing(adb, _Discovery()));
  });
  tearDown(getIt.reset);

  testWidgets('QR tab shows a fresh ADB pairing code', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: simuTheme(Brightness.dark),
        home: Scaffold(body: QrTab(onConnected: (_) {})),
      ),
    );

    final qr = tester.widget<QrView>(find.byType(QrView));
    expect(
      qr.data,
      matches(RegExp(r'^WIFI:T:ADB;S:simutil-\w{6};P:\w{10};;$')),
    );
    expect(find.text('Waiting for the phone to scan…'), findsOneWidget);

    // Discovery ended without the phone: a retry gives a new code.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(find.text('Try again'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(tester.widget<QrView>(find.byType(QrView)).data, isNot(qr.data));
  });

  testWidgets('tabs stay put while a pairing runs, so its result is kept', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: simuTheme(Brightness.dark),
        home: Scaffold(body: ConnectDeviceDialog(onConnected: (_) {})),
      ),
    );
    SimuButton tab(String label) =>
        tester.widget<SimuButton>(find.widgetWithText(SimuButton, label));

    await tester.tap(find.text('Pairing code'));
    await tester.pump();
    await tester.tap(find.text('Enter manually'));
    await tester.pump();
    await tester.enterText(
      find.byType(EditableText).first,
      '192.168.1.20:37123',
    );
    await tester.enterText(find.byType(EditableText).last, '123456');
    await tester.tap(find.text('Pair'));
    await tester.pump();

    expect(find.text('Pairing with 192.168.1.20:37123…'), findsOneWidget);
    expect(tab('QR code').onPressed, isNull);
    expect(tab('IP address').onPressed, isNull);

    // A failed pairing frees the tabs again.
    adb.pairing!.complete(
      const AdbConnectResult(success: false, message: 'wrong code'),
    );
    await tester.pump();
    expect(find.text('wrong code'), findsOneWidget);
    expect(tab('QR code').onPressed, isNotNull);
    expect(tab('IP address').onPressed, isNotNull);

    // So does a pairing that throws.
    await tester.tap(find.text('Pair'));
    await tester.pump();
    expect(tab('QR code').onPressed, isNull);
    adb.pairing!.completeError(StateError('adb vanished'));
    await tester.pump();
    expect(find.textContaining('adb vanished'), findsOneWidget);
    expect(tab('QR code').onPressed, isNotNull);
    expect(tab('IP address').onPressed, isNotNull);
  });
}
