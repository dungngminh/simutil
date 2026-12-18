@TestOn('linux || mac-os')
library;

import 'dart:io';

import 'package:nocterm/nocterm.dart';
import 'package:simutil/src/tui/dialogs/logcat/logcat_dialog.dart';
import 'package:simutil_core/testing.dart';
import 'package:test/test.dart' hide isEmpty, isNotEmpty;

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('simutil_adb_'));
  tearDown(() => dir.deleteSync(recursive: true));

  /// A stand-in for adb running [script].
  Future<String> fakeAdb(String script) async {
    final adb = File('${dir.path}/adb')
      ..writeAsStringSync('#!/bin/sh\n$script\n');
    await Process.run('chmod', ['+x', adb.path]);
    return adb.path;
  }

  /// The log line shown as selected (reverse video).
  String selectedLine(NoctermTester tester) => tester.terminalState
      .getStyledText()
      .where((t) => t.style.reverse)
      .map((t) => t.text)
      .join()
      .trim();

  /// A fake adb line that waits until the test calls [go].
  String waitForGo() => 'while [ ! -f ${dir.path}/go ]; do sleep 0.05; done';
  void go() => File('${dir.path}/go').createSync();

  Future<void> pumpUntil(NoctermTester tester, String text) async {
    for (var i = 0; i < 50; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (tester.renderToString().contains(text)) return;
    }
  }

  test('Ctrl+C is left to the app; c clears the log', () async {
    // Like logcat: prints a line and keeps running.
    final adb = await fakeAdb('echo "I/Test: hello"\nexec sleep 30');
    await testNocterm('logcat ctrl+c', (tester) async {
      await tester.pumpComponent(
        LogcatDialog(
          device: testAndroidEmulator(),
          adbPath: adb,
          onClose: () {},
        ),
      );
      await pumpUntil(tester, 'I/Test: hello');
      expect(tester.renderToString(), contains('I/Test: hello'));

      await tester.sendKeyEvent(
        const KeyboardEvent(
          logicalKey: LogicalKey.keyC,
          modifiers: ModifierKeys(ctrl: true),
        ),
      );
      expect(tester.renderToString(), contains('I/Test: hello'));

      await tester.sendKey(LogicalKey.keyC);
      expect(tester.renderToString(), isNot(contains('I/Test: hello')));
    });
  });

  test('shows adb errors and when adb exits', () async {
    final adb = await fakeAdb('echo "error: device not found" >&2\nexit 1');

    await testNocterm(
      'logcat adb error',
      (tester) async {
        await tester.pumpComponent(
          LogcatDialog(
            device: testAndroidEmulator(),
            adbPath: adb,
            onClose: () {},
          ),
        );
        await pumpUntil(tester, 'exited (1)');
        await pumpUntil(tester, 'device not found');

        final screen = tester.renderToString();
        expect(screen, contains('[adb] error: device not found'));
        expect(screen, contains('adb logcat exited (1)'));

        // A filter that matches no log line keeps them visible.
        await tester.sendKey(LogicalKey.slash);
        await tester.enterText('MyAppTag');
        final filtered = tester.renderToString();
        expect(filtered, contains('[adb] error: device not found'));
        expect(filtered, contains('adb logcat exited (1)'));
      },
      // Room for both lines; their order depends on the pipes.
      size: const Size(100, 60),
    );
  });

  test('the selected line stays put while new lines arrive', () async {
    final adb = await fakeAdb(
      'for i in 1 2 3 4 5; do echo "I/Test: line \$i"; done\n'
      // The rest waits for the test, so it lands after the selection.
      '${waitForGo()}\n'
      'for i in 6 7 8; do echo "I/Test: line \$i"; done\n'
      'exec sleep 30',
    );
    await testNocterm('logcat selection', (tester) async {
      await tester.pumpComponent(
        LogcatDialog(
          device: testAndroidEmulator(),
          adbPath: adb,
          onClose: () {},
        ),
      );
      await pumpUntil(tester, 'line 5');

      await tester.sendArrowUp();
      await tester.sendArrowUp();
      expect(selectedLine(tester), 'I/Test: line 3');

      go();
      await pumpUntil(tester, 'line 8');
      expect(tester.renderToString(), contains('line 8'));
      expect(selectedLine(tester), 'I/Test: line 3');
    }, size: const Size(100, 40));
  });

  test('the selection follows its line when the buffer is full', () async {
    final adb = await fakeAdb(
      'for i in \$(seq 1 10); do echo "I/Test: line \$i"; done\n'
      // The rest waits for the test, so it lands after the selection.
      '${waitForGo()}\n'
      'for i in 11 12 13; do echo "I/Test: line \$i"; done\n'
      'exec sleep 30',
    );
    await testNocterm('logcat full buffer', (tester) async {
      await tester.pumpComponent(
        LogcatDialog(
          device: testAndroidEmulator(),
          adbPath: adb,
          onClose: () {},
          maxLines: 10,
        ),
      );
      await pumpUntil(tester, 'line 10');
      expect(tester.renderToString(), contains('line 10'));

      await tester.sendArrowUp();
      await tester.sendArrowUp();
      expect(selectedLine(tester), 'I/Test: line 8');

      go();
      await pumpUntil(tester, 'line 13');
      expect(tester.renderToString(), contains('line 13'));
      expect(selectedLine(tester), 'I/Test: line 8');
    }, size: const Size(100, 40));
  });

  test('a hidden line leaving the buffer keeps the selection', () async {
    final adb = await fakeAdb(
      'for i in 1 2 3; do echo "I/Drop: line \$i"; done\n'
      'for i in 4 5 6 7 8 9 10; do echo "I/Keep: line \$i"; done\n'
      '${waitForGo()}\n'
      'for i in 11 12 13; do echo "I/Keep: line \$i"; done\n'
      'exec sleep 30',
    );
    await testNocterm('logcat filtered buffer', (tester) async {
      await tester.pumpComponent(
        LogcatDialog(
          device: testAndroidEmulator(),
          adbPath: adb,
          onClose: () {},
          maxLines: 10,
        ),
      );
      await pumpUntil(tester, 'line 10');
      // Pick a line, then filter the Drop lines out.
      await tester.sendArrowUp();
      await tester.sendKey(LogicalKey.slash);
      await tester.enterText('Keep');
      final before = selectedLine(tester);
      expect(before, startsWith('I/Keep'));

      // Lines 1-3 leave the buffer, but were not shown.
      go();
      await pumpUntil(tester, 'line 13');
      expect(tester.renderToString(), contains('line 13'));
      expect(selectedLine(tester), before);
    }, size: const Size(100, 40));
  });
}
