import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_core/testing.dart';
import 'package:simutil_harmony/simutil_harmony.dart';
import 'package:test/test.dart';

const _emulatorJson = '''
[
  {
    "name": "Mate 90 Pro",
    "deviceType": "phone",
    "os.osVersion": "HarmonyOS 7.0.0(26.0.1)",
    "os.apiVersion": "26.0.1",
    "instancePath": "/tmp/instances/Mate 90 Pro",
    "imageRoot": "/tmp/images",
    "isRunning": "false",
    "hw.lcd.single.width": "1280",
    "hw.lcd.single.height": "2832"
  },
  {
    "name": "Running Instance",
    "deviceType": "phone",
    "os.osVersion": "HarmonyOS 7.0.0(26.0.1)",
    "isRunning": "true"
  }
]
''';

const _targets =
    '127.0.0.1:5555\tTCP\tConnected\tlocalhost\thdc\n'
    '192.168.31.9:40817\tTCP\tConnected\tlocalhost\thdc\n';

const _layout = '''
{
  "attributes": {"bounds": "[0,0][1320,2232]"},
  "children": [
    {
      "attributes": {
        "bounds": "[100,200][500,300]",
        "id": "ok_button",
        "text": "OK",
        "visible": "true"
      },
      "children": []
    }
  ]
}
''';

void main() {
  late Directory temp;
  late List<FakeCommandCall> calls;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('simutil_harmony_');
    calls = [];
  });

  tearDown(() {
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  HarmonyDeviceService service(
    FakeCommandExec exec, {
    bool isMacOS = true,
    String? screenshotDirectory,
    HarmonyEmulatorProcessStarter? startProcess,
    Duration launchGracePeriod = const Duration(seconds: 5),
  }) => HarmonyDeviceService(
    exec,
    hdcPathOverride: '/fake/hdc',
    emulatorPathOverride: '/fake/Emulator',
    environment: {'HOME': '/Users/me'},
    fileExists: (path) => path == '/fake/hdc' || path == '/fake/Emulator',
    isMacOS: isMacOS,
    screenshotDirectoryOverride: screenshotDirectory,
    startProcess: startProcess,
    launchGracePeriod: launchGracePeriod,
  );

  FakeCommandExec exec(
    CommandResult? Function(String command, List<String> arguments) handler,
  ) {
    return FakeCommandExec((command, arguments) {
      calls.add(
        FakeCommandCall(command: command, arguments: List.of(arguments)),
      );
      return handler(command, arguments);
    });
  }

  group('paths', () {
    test('uses explicit overrides', () {
      final svc = service(exec((_, _) => null));
      expect(svc.hdcPath, '/fake/hdc');
      expect(svc.emulatorPath, '/fake/Emulator');
      expect(svc.emulatorAvailable, isTrue);
    });

    test('uses the DevEco default when nothing is configured', () {
      final svc = HarmonyDeviceService(
        FakeCommandExec((_, _) => null),
        environment: {'HOME': '/Users/me'},
        fileExists: (_) => false,
        isMacOS: true,
      );
      expect(
        svc.emulatorPath,
        '/Applications/DevEco-Studio.app/Contents/tools/emulator/Emulator',
      );
      expect(svc.emulatorAvailable, isFalse);
      expect(svc.hdcPath, 'hdc');
    });

    test('reports an actionable error off macOS', () async {
      final svc = service(exec((_, _) => FakeCommandExec.ok()), isMacOS: false);
      expect(svc.emulatorAvailable, isTrue);
      // Even with a working binary, starting an emulator is unsupported off
      // macOS unless SIMUTIL_HARMONY_EMULATOR is set.
      final plain = HarmonyDeviceService(
        FakeCommandExec((_, _) => FakeCommandExec.ok()),
        hdcPathOverride: '/fake/hdc',
        environment: {'HOME': '/Users/me'},
        fileExists: (path) => path == '/fake/hdc',
        isMacOS: false,
      );
      await expectLater(
        plain.launchDevice(deviceId: 'Mate 90 Pro'),
        throwsA(
          isA<UnsupportedError>().having(
            (e) => e.message,
            'message',
            contains('macOS'),
          ),
        ),
      );
    });
  });

  test('isAvailable follows hdc version', () async {
    final ok = service(
      exec(
        (command, arguments) => arguments.first == 'version'
            ? FakeCommandExec.ok('Ver 3.2.0f')
            : null,
      ),
    );
    expect(await ok.isAvailable(), isTrue);

    final missing = service(exec((_, _) => FakeCommandExec.fail('nope')));
    expect(await missing.isAvailable(), isFalse);
  });

  group('discovery', () {
    test('lists emulator instances with running state', () async {
      final svc = service(
        exec((command, arguments) {
          if (command == '/fake/Emulator' && arguments.contains('-list')) {
            return FakeCommandExec.ok(_emulatorJson);
          }
          if (command == '/fake/hdc' && arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          return null;
        }),
      );

      final devices = await svc.getSimulators();
      expect(devices, hasLength(2));
      expect(devices[0].id, 'Mate 90 Pro');
      expect(devices[0].os, DeviceOs.harmony);
      expect(devices[0].state, DeviceState.shutdown);
      expect(devices[0].platform, 'HarmonyOS 7.0.0(26.0.1)');
      expect(devices[1].state, DeviceState.booted);
    });

    test('marks a running instance booting until hdc connects', () async {
      final svc = service(
        exec((command, arguments) {
          if (command == '/fake/Emulator' && arguments.contains('-list')) {
            return FakeCommandExec.ok(_emulatorJson);
          }
          return FakeCommandExec.ok('');
        }),
      );

      final devices = await svc.getSimulators();
      expect(devices[1].state, DeviceState.booting);
    });

    test('lists physical devices with model and API level', () async {
      final svc = service(
        exec((command, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          if (arguments.contains('const.product.name')) {
            return FakeCommandExec.ok('HUAWEI Pura X View\n');
          }
          if (arguments.contains('const.ohos.apiversion')) {
            return FakeCommandExec.ok('26\n');
          }
          return null;
        }),
      );

      final devices = await svc.getPhysicalDevices();
      final phone = devices.single;
      expect(phone.id, '192.168.31.9:40817');
      expect(phone.name, 'HUAWEI Pura X View');
      expect(phone.platform, 'HarmonyOS API 26');
      expect(phone.type, DeviceType.physical);
      expect(phone.state, DeviceState.booted);
    });

    test('watches hdc targets and emits only when they change', () {
      var targets = _targets;
      final svc = service(exec((_, _) => FakeCommandExec.ok(targets)));
      fakeAsync((async) {
        final events = <void>[];
        final sub = svc.watchDevices().listen(events.add);
        async
          ..flushMicrotasks()
          ..elapse(const Duration(seconds: 3))
          ..flushMicrotasks();
        expect(events, isEmpty);

        targets = '$_targets\n10.0.0.2:1234\tTCP\tConnected\tlocalhost\thdc\n';
        async
          ..elapse(const Duration(seconds: 3))
          ..flushMicrotasks();
        expect(events, hasLength(1));

        sub.cancel();
        async.flushMicrotasks();
      });
    });
  });

  group('lifecycle', () {
    test('launchDevice starts headless detached with extra args', () async {
      final process = _FakeProcess();
      addTearDown(process.close);
      final starts = <({List<String> args, ProcessStartMode mode})>[];
      final svc = service(
        exec((_, _) => null),
        launchGracePeriod: const Duration(milliseconds: 50),
        startProcess:
            (executable, arguments, {mode = ProcessStartMode.normal}) {
              starts.add((args: arguments, mode: mode));
              return Future.value(process);
            },
      );

      await svc.launchDevice(
        deviceId: 'Mate 90 Pro',
        headless: true,
        additionalArgs: ['-bootMode', 'reset'],
      );

      expect(starts.single.args, [
        '-start',
        'Mate 90 Pro',
        '-noWindow',
        '-streamOutput',
        '-bootMode',
        'reset',
      ]);
      expect(starts.single.mode, ProcessStartMode.detachedWithStdio);
      expect(process.stdoutCancelled, isTrue);
    });

    test('launchDevice explains an unaccepted licence', () async {
      final process = _FakeProcess()
        ..writeStdout(
          'Please read and accept the HarmonyOS software license agreement',
        )
        ..close();
      addTearDown(process.close);
      final svc = service(
        exec((_, _) => null),
        launchGracePeriod: const Duration(milliseconds: 50),
        startProcess: (_, _, {mode = ProcessStartMode.normal}) =>
            Future.value(process),
      );

      await expectLater(
        svc.launchDevice(deviceId: 'Mate 90 Pro'),
        throwsA(
          isA<DeviceLaunchException>().having(
            (e) => e.message,
            'message',
            allOf(contains('-license accept'), contains('/fake/Emulator')),
          ),
        ),
      );
    });

    test('launchDevice reports a failed start', () async {
      final process = _FakeProcess()
        ..writeStderr('[Fail][E100] instance not exist')
        ..close();
      addTearDown(process.close);
      final svc = service(
        exec((_, _) => null),
        launchGracePeriod: const Duration(milliseconds: 50),
        startProcess: (_, _, {mode = ProcessStartMode.normal}) =>
            Future.value(process),
      );

      await expectLater(
        svc.launchDevice(deviceId: 'Nope'),
        throwsA(
          isA<DeviceLaunchException>().having(
            (e) => e.message,
            'message',
            contains('instance not exist'),
          ),
        ),
      );
    });

    test('shutdown and delete use the Emulator CLI', () async {
      final svc = service(exec((_, _) => FakeCommandExec.ok()));
      expect(await svc.shutdownSimulator(deviceId: 'A'), isTrue);
      expect(await svc.deleteSimulator(deviceId: 'A'), isTrue);

      expect(calls[0].arguments, ['-stop', 'A']);
      expect(calls[1].arguments, ['-delete', 'A', '-force']);
    });

    test('create rejects hyphens with a reason', () async {
      final svc = service(exec((_, _) => FakeCommandExec.ok()));
      await expectLater(
        svc.createSimulator(
          name: 'my-instance',
          deviceType: 'Phone',
          osVersion: 'HarmonyOS 7.0.0(26.0.1)',
        ),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message.toString(),
            'message',
            contains('hyphens'),
          ),
        ),
      );
      expect(calls, isEmpty);
    });

    test('create passes device type and OS version', () async {
      final svc = service(exec((_, _) => FakeCommandExec.ok()));
      await svc.createSimulator(
        name: 'My Phone_1+',
        deviceType: 'Phone',
        osVersion: 'HarmonyOS 7.0.0(26.0.1)',
      );

      expect(calls.single.arguments, [
        '-create',
        'My Phone_1+',
        '-deviceType',
        'Phone',
        '-osVersion',
        'HarmonyOS 7.0.0(26.0.1)',
      ]);
    });

    test('wipeData removes the instance state files', () async {
      final instanceDir = Directory('${temp.path}/Mate 90 Pro')
        ..createSync(recursive: true);
      for (final name in harmonyWipedFiles) {
        File('${instanceDir.path}/$name').writeAsStringSync('x');
      }
      final svc = service(
        exec(
          (_, _) => FakeCommandExec.ok('''
          [{"name":"Mate 90 Pro","isRunning":"false",
            "instancePath":"${instanceDir.path}"}]
        '''),
        ),
      );

      expect(await svc.wipeData(deviceId: 'Mate 90 Pro'), isTrue);
      for (final name in harmonyWipedFiles) {
        expect(File('${instanceDir.path}/$name').existsSync(), isFalse);
      }
    });

    test('wipeData refuses a running instance', () async {
      final svc = service(
        exec(
          (_, _) => FakeCommandExec.ok('''
          [{"name":"A","isRunning":"true","instancePath":"/tmp/A"}]
        '''),
        ),
      );
      expect(await svc.wipeData(deviceId: 'A'), isFalse);
    });
  });

  group('hdc operations', () {
    test('install succeeds on a successful bundle message', () async {
      final svc = service(
        exec((_, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          if (arguments.contains('install')) {
            return FakeCommandExec.ok('install bundle successfully.');
          }
          return FakeCommandExec.fail('no');
        }),
      );

      await svc.install(deviceId: '192.168.31.9:40817', path: '/tmp/app.hap');
      final install = calls.last;
      expect(install.arguments, [
        '-t',
        '192.168.31.9:40817',
        'install',
        '-r',
        '/tmp/app.hap',
      ]);
    });

    test('install throws on [Fail] output', () async {
      final svc = service(
        exec((_, _) => FakeCommandExec.ok('[Fail][E006001] not found')),
      );
      await expectLater(
        svc.install(deviceId: '192.168.31.9:40817', path: '/tmp/app.hap'),
        throwsA(isA<StateError>()),
      );
    });

    test('uninstall uses -n', () async {
      final svc = service(
        exec((_, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          return FakeCommandExec.ok('uninstall bundle successfully.');
        }),
      );
      await svc.uninstall(
        deviceId: '192.168.31.9:40817',
        bundleName: 'com.example.app',
      );
      expect(calls.last.arguments, [
        '-t',
        '192.168.31.9:40817',
        'uninstall',
        '-n',
        'com.example.app',
      ]);
    });

    test('logs asks hilog for the last lines non-blocking', () async {
      final svc = service(
        exec((_, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          return FakeCommandExec.ok('log line\n');
        }),
      );
      expect(await svc.logs('192.168.31.9:40817', lines: 50), contains('log'));
      expect(calls.last.arguments, [
        '-t',
        '192.168.31.9:40817',
        'hilog',
        '-x',
        '-z',
        '50',
      ]);
    });

    test('screenSize comes from the emulator config', () async {
      final svc = service(exec((_, _) => FakeCommandExec.ok(_emulatorJson)));
      expect(await svc.screenSize('Mate 90 Pro'), (1280, 2832));
    });

    test(
      'screenshot on a physical device snapshots and pulls the file',
      () async {
        final svc = service(
          exec((command, arguments) {
            if (arguments.contains('targets')) {
              return FakeCommandExec.ok(_targets);
            }
            if (arguments.contains('-list')) {
              return FakeCommandExec.ok('[]');
            }
            if (arguments.contains('snapshot_display')) {
              return FakeCommandExec.ok('');
            }
            if (arguments.contains('recv')) {
              File(arguments.last).writeAsBytesSync([1, 2, 3]);
              return FakeCommandExec.ok('File received');
            }
            return FakeCommandExec.ok('');
          }),
        );

        expect(await svc.screenshot('192.168.31.9:40817'), [1, 2, 3]);
        final snapshot = calls.firstWhere(
          (c) => c.arguments.contains('snapshot_display'),
        );
        expect(snapshot.arguments, contains('-f'));
      },
    );

    test('screenshot on an emulator falls back to the newest PNG', () async {
      final pictures = Directory('${temp.path}/Pictures')..createSync();
      final svc = service(
        exec((command, arguments) {
          if (arguments.contains('-list')) {
            return FakeCommandExec.ok(_emulatorJson);
          }
          if (arguments.contains('-screenshot')) {
            // Emulator 26.0.1 ignores -screenshotPath and writes here.
            File(
              '${pictures.path}/Screenshot_now.png',
            ).writeAsBytesSync([9, 8, 7]);
            return FakeCommandExec.ok('');
          }
          return FakeCommandExec.ok('[]');
        }),
        screenshotDirectory: pictures.path,
      );

      expect(await svc.screenshot('Mate 90 Pro'), [9, 8, 7]);
    });

    test('tap uses uitest for hardware and -click for emulators', () async {
      var emulatorRunning = false;
      final svc = service(
        exec((command, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          if (arguments.contains('-list')) {
            return FakeCommandExec.ok(emulatorRunning ? _emulatorJson : '[]');
          }
          return FakeCommandExec.ok('');
        }),
      );

      await svc.tap('192.168.31.9:40817', 10, 20);
      expect(calls.last.arguments, [
        '-t',
        '192.168.31.9:40817',
        'shell',
        'uitest',
        'uiInput',
        'click',
        '10',
        '20',
      ]);

      emulatorRunning = true;
      await svc.tap('Running Instance', 30, 40);
      expect(calls.last.command, '/fake/Emulator');
      expect(calls.last.arguments, [
        '-instance',
        'Running Instance',
        '-click',
        '30 40',
      ]);
    });

    test('tapWidget clicks the widget id on an emulator', () async {
      final svc = service(exec((_, _) => FakeCommandExec.ok(_emulatorJson)));
      await svc.tapWidget('Running Instance', 'ok_button');
      expect(calls.last.arguments, [
        '-instance',
        'Running Instance',
        '-click',
        'ok_button',
      ]);
    });

    test('swipe and key events use the right tool', () async {
      var emulatorRunning = false;
      final svc = service(
        exec((command, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          if (arguments.contains('-list')) {
            return FakeCommandExec.ok(emulatorRunning ? _emulatorJson : '[]');
          }
          return FakeCommandExec.ok('');
        }),
      );

      await svc.swipe('192.168.31.9:40817', fromX: 1, fromY: 2, toX: 3, toY: 4);
      expect(calls.last.arguments.sublist(calls.last.arguments.length - 5), [
        'swipe',
        '1',
        '2',
        '3',
        '4',
      ]);

      await svc.keyEvent('192.168.31.9:40817', 'Back');
      expect(calls.last.arguments.sublist(calls.last.arguments.length - 2), [
        'keyEvent',
        'Back',
      ]);

      emulatorRunning = true;
      await svc.keyEvent('Running Instance', 'Power');
      expect(calls.last.arguments, ['-instance', 'Running Instance', '-power']);
    });

    test('elements reads and parses uitest dumpLayout', () async {
      final svc = service(
        exec((command, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          if (arguments.contains('-list')) {
            return FakeCommandExec.ok('[]');
          }
          if (arguments.contains('dumpLayout')) {
            return FakeCommandExec.ok(
              'DumpLayout saved to:/data/local/tmp/layout_1.json',
            );
          }
          if (arguments.contains('recv')) {
            File(arguments.last).writeAsStringSync(_layout);
            return FakeCommandExec.ok('');
          }
          return FakeCommandExec.ok('');
        }),
      );

      final elements = await svc.elements('192.168.31.9:40817');
      expect(elements.single.id, 'ok_button');
      expect(elements.single.label, 'OK');
    });

    test('port forwarding and connections go through hdc', () async {
      final svc = service(exec((_, _) => FakeCommandExec.ok('connect OK')));

      expect(
        await svc.forwardPort(
          deviceId: '192.168.31.9:40817',
          localPort: 18000,
          remoteNode: 'localabstract:uitest_socket',
        ),
        isTrue,
      );
      expect(calls.last.arguments, [
        '-t',
        '192.168.31.9:40817',
        'fport',
        'tcp:18000',
        'localabstract:uitest_socket',
      ]);

      expect(
        await svc.reversePort(localPort: 9000, remoteNode: 'tcp:9000'),
        isTrue,
      );
      expect(calls.last.arguments, ['rport', 'tcp:9000', 'tcp:9000']);

      final connected = await svc.connect('192.168.31.9:40817');
      expect(connected.success, isTrue);
      expect(calls.last.arguments, ['tconn', '192.168.31.9:40817']);
    });
  });

  group('automation', () {
    HarmonyAutomation automation(FakeCommandExec exec) =>
        HarmonyAutomation(service(exec));

    test('install delegates to the service', () async {
      final auto = automation(
        exec((_, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          return FakeCommandExec.ok('install bundle successfully.');
        }),
      );
      final device = Device.harmony(
        id: '192.168.31.9:40817',
        name: 'Pura',
        state: DeviceState.booted,
        type: DeviceType.physical,
      );
      await auto.install(device, '/tmp/a.hap');
      expect(
        calls.last.arguments,
        containsAll(['install', '-r', '/tmp/a.hap']),
      );
    });

    test('launch uses aa start with the bundle name', () async {
      final auto = automation(
        exec((_, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          return FakeCommandExec.ok('start ability successfully.');
        }),
      );
      final device = Device.harmony(
        id: '192.168.31.9:40817',
        name: 'Pura',
        state: DeviceState.booted,
        type: DeviceType.physical,
      );
      await auto.launch(device, 'com.example.app');
      expect(calls.last.arguments.sublist(calls.last.arguments.length - 4), [
        'aa',
        'start',
        '-b',
        'com.example.app',
      ]);
    });

    test('elements and tapElement use the device layout', () async {
      final auto = automation(
        exec((_, arguments) {
          if (arguments.contains('targets')) {
            return FakeCommandExec.ok(_targets);
          }
          if (arguments.contains('-list')) {
            return FakeCommandExec.ok('[]');
          }
          if (arguments.contains('dumpLayout')) {
            return FakeCommandExec.ok(
              'DumpLayout saved to:/data/local/tmp/layout_1.json',
            );
          }
          if (arguments.contains('recv')) {
            File(arguments.last).writeAsStringSync(_layout);
            return FakeCommandExec.ok('');
          }
          return FakeCommandExec.ok('');
        }),
      );
      final device = Device.harmony(
        id: '192.168.31.9:40817',
        name: 'Pura',
        state: DeviceState.booted,
        type: DeviceType.physical,
      );

      final elements = await auto.elements(device);
      expect(await auto.tapElement(device, elements.single), isTrue);
      expect(calls.last.arguments.sublist(calls.last.arguments.length - 3), [
        'click',
        '300',
        '250',
      ]);
    });
  });
}

class _FakeProcess implements Process {
  final _stdout = StreamController<List<int>>();
  final _stderr = StreamController<List<int>>();
  bool stdoutCancelled = false;
  bool stderrCancelled = false;

  void writeStdout(String text) => _stdout.add(utf8.encode(text));

  void writeStderr(String text) => _stderr.add(utf8.encode(text));

  /// Closes both pipes, like an exited process.
  void close() {
    if (!_stdout.isClosed) unawaited(_stdout.close());
    if (!_stderr.isClosed) unawaited(_stderr.close());
  }

  @override
  Stream<List<int>> get stdout {
    _stdout.onCancel = () => stdoutCancelled = true;
    return _stdout.stream;
  }

  @override
  Stream<List<int>> get stderr {
    _stderr.onCancel = () => stderrCancelled = true;
    return _stderr.stream;
  }

  @override
  final IOSink stdin = IOSink(StreamController<List<int>>().sink);

  @override
  int get pid => 4242;

  @override
  Future<int> get exitCode =>
      throw StateError('exitCode is not available for detached processes');

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => false;
}
