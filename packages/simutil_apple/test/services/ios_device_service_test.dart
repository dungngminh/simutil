import 'dart:convert';
import 'dart:io';

import 'package:simutil_apple/src/ios_device_service.dart';
import 'package:simutil_apple/src/models/simulator_launch_exception.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_core/testing.dart';
import 'package:test/test.dart';

void main() {
  group('extractPlatformName', () {
    test('formats an iOS runtime key', () {
      expect(
        IOSDeviceService.extractPlatformName(
          'com.apple.CoreSimulator.SimRuntime.iOS-17-2',
        ),
        'iOS 17.2',
      );
    });

    test('formats a watchOS runtime key', () {
      expect(
        IOSDeviceService.extractPlatformName(
          'com.apple.CoreSimulator.SimRuntime.watchOS-10-0',
        ),
        'watchOS 10.0',
      );
    });
  });

  group('parseSimulators', () {
    test('keeps available devices and maps their state/platform', () {
      final jsonStr = jsonEncode({
        'devices': {
          'com.apple.CoreSimulator.SimRuntime.iOS-17-2': [
            {
              'udid': 'udid-1',
              'name': 'iPhone 15',
              'state': 'Booted',
              'isAvailable': true,
            },
            {
              'udid': 'udid-2',
              'name': 'iPhone 15 Pro',
              'state': 'Shutdown',
              'isAvailable': false,
            },
          ],
        },
      });

      final devices = IOSDeviceService.parseSimulators(jsonStr);

      expect(devices, hasLength(1));
      expect(devices.single.id, 'udid-1');
      expect(devices.single.name, 'iPhone 15');
      expect(devices.single.platform, 'iOS 17.2');
      expect(devices.single.state, DeviceState.booted);
      expect(devices.single.type, DeviceType.simulator);
    });

    test('returns empty list when no devices key present', () {
      expect(IOSDeviceService.parseSimulators('{}'), isEmpty);
    });
  });

  group('parsePhysicalDevices', () {
    test('keeps connected devices and skips disconnected ones', () {
      final json = {
        'result': {
          'devices': [
            {
              'identifier': 'id-connected',
              'deviceProperties': {
                'name': 'My iPhone',
                'osVersionNumber': '17.2',
              },
              'hardwareProperties': {'reality': 'physical'},
              'connectionProperties': {'tunnelState': 'connected'},
            },
            {
              'identifier': 'id-disconnected',
              'deviceProperties': {
                'name': 'Old iPhone',
                'osVersionNumber': '16.0',
              },
              'connectionProperties': {'tunnelState': 'disconnected'},
            },
          ],
        },
      };

      final devices = IOSDeviceService.parsePhysicalDevices(json);

      expect(devices, hasLength(1));
      expect(devices.single.id, 'id-connected');
      expect(devices.single.name, 'My iPhone');
      expect(devices.single.platform, 'iOS 17.2');
      expect(devices.single.type, DeviceType.physical);
      expect(devices.single.state, DeviceState.booted);
    });

    test('keeps a device on a cable before its tunnel opens', () {
      final json = {
        'result': {
          'devices': [
            {
              'identifier': 'id-wired',
              'deviceProperties': {
                'name': 'My iPhone',
                'osVersionNumber': '26.0',
              },
              'hardwareProperties': {'reality': 'physical'},
              'connectionProperties': {
                'transportType': 'wired',
                'tunnelState': 'disconnected',
              },
            },
          ],
        },
      };

      final devices = IOSDeviceService.parsePhysicalDevices(json);

      expect(devices.single.id, 'id-wired');
    });

    test('drops booted simulators that devicectl reports as connected', () {
      final json = {
        'result': {
          'devices': [
            {
              'identifier': 'sim-booted',
              'deviceProperties': {
                'name': 'iPhone 17',
                'osVersionNumber': '27.0',
              },
              'hardwareProperties': {'reality': 'simulated'},
              'connectionProperties': {'tunnelState': 'connected'},
            },
            {
              'identifier': 'sim-properties',
              'deviceProperties': {
                'name': 'iPhone 18 Pro',
                'osVersionNumber': '27.0',
              },
              'properties': {
                'hardware': {'reality': 'simulated'},
              },
              'connectionProperties': {'tunnelState': 'connected'},
            },
          ],
        },
      };

      expect(IOSDeviceService.parsePhysicalDevices(json), isEmpty);
    });

    test('returns empty list for missing result', () {
      expect(IOSDeviceService.parsePhysicalDevices({}), isEmpty);
    });

    test('uses the hardware UDID over the CoreDevice identifier', () {
      final json = {
        'result': {
          'devices': [
            {
              'identifier': 'BB41C231-E589-59F1-B499-80349FE48FA5',
              'deviceProperties': {'name': 'iPhone', 'osVersionNumber': '26'},
              'hardwareProperties': {
                'reality': 'physical',
                'udid': '00008130-000A2DDA1AE0001C',
              },
              'connectionProperties': {'transportType': 'wired'},
            },
          ],
        },
      };

      expect(
        IOSDeviceService.parsePhysicalDevices(json).single.id,
        '00008130-000A2DDA1AE0001C',
      );
    });
  });

  group('getPhysicalDevices', () {
    final usbmuxPhone = Device.ios(
      id: 'U1',
      name: 'iPhone',
      state: DeviceState.booted,
      type: DeviceType.physical,
    );

    test('uses usbmuxd without running devicectl', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec((_, _) {
        throw StateError('devicectl should not run');
      });
      final service = IOSDeviceService(
        exec,
        listUsbmuxDevices: () async => [usbmuxPhone],
      );

      expect(await service.getPhysicalDevices(), [usbmuxPhone]);
      expect(exec.calls, isEmpty);
    });

    test('falls back to devicectl when usbmuxd does not answer', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec((_, _) => null);
      final service = IOSDeviceService(
        exec,
        pathExists: (_) => false,
        listUsbmuxDevices: () async => null,
      );

      await expectLater(
        service.getPhysicalDevices(),
        throwsA(isA<DeviceListException>()),
      );
      expect(exec.calls.map((c) => c.arguments.first), contains('devicectl'));
    });

    test('no devicectl (Xcode not installed) lists nothing', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec(
        (_, args) => args.first == 'devicectl'
            ? FakeCommandExec.fail(
                'xcrun: error: unable to find utility "devicectl"',
                '',
                72,
              )
            : null,
      );
      final service = IOSDeviceService(
        exec,
        pathExists: (_) => false,
        listUsbmuxDevices: () async => null,
      );

      expect(await service.getPhysicalDevices(), isEmpty);
    });
  });

  group('getSimulators', () {
    test('throws a DeviceListException when simctl fails', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec(
        (_, _) => FakeCommandExec.fail('CoreSimulatorService connection'),
      );

      await expectLater(
        IOSDeviceService(exec).getSimulators(),
        throwsA(
          isA<DeviceListException>().having(
            (e) => e.message,
            'message',
            'simctl list exited with 1: CoreSimulatorService connection',
          ),
        ),
      );
    });

    test('throws a DeviceListException on unreadable output', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec((_, _) => FakeCommandExec.ok('not json'));

      await expectLater(
        IOSDeviceService(exec).getSimulators(),
        throwsA(isA<DeviceListException>()),
      );
    });

    test('no simctl (Xcode not installed) lists nothing', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec(
        (_, _) => FakeCommandExec.fail(
          'xcrun: error: unable to find utility "simctl"',
          '',
          72,
        ),
      );

      expect(await IOSDeviceService(exec).getSimulators(), isEmpty);
    });

    test('no developer tools (invalid developer path) lists nothing', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec(
        (_, _) => FakeCommandExec.fail(
          'xcrun: error: invalid active developer path '
          '(/Library/Developer/CommandLineTools), missing xcrun at: '
          '/Library/Developer/CommandLineTools/usr/bin/xcrun',
        ),
      );

      expect(await IOSDeviceService(exec).getSimulators(), isEmpty);
    });

    test('a removed Xcode still selected lists nothing', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec(
        (_, _) => FakeCommandExec.fail(
          'xcrun: error: active developer path '
          '("/Applications/Xcode.app/Contents/Developer") does not exist',
        ),
      );

      expect(await IOSDeviceService(exec).getSimulators(), isEmpty);
    });

    test('no xcrun lists nothing', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec(
        (command, _) => throw ProcessException(command, const []),
      );

      expect(await IOSDeviceService(exec).getSimulators(), isEmpty);
    });
  });

  group('launchDevice', () {
    const udid = 'A3CE2FEC-A918-4096-BBC4-857ACE5B56E8';

    IOSDeviceService service(
      CommandResult? Function(String command, List<String> args) handler,
    ) => IOSDeviceService(FakeCommandExec(handler), pathExists: (_) => false);

    test('boots and opens the Simulator app', () async {
      final exec = FakeCommandExec((_, _) => FakeCommandExec.ok());
      await IOSDeviceService(
        exec,
        pathExists: (_) => false,
      ).launchDevice(deviceId: udid);

      expect(exec.calls.first.arguments, ['simctl', 'boot', udid]);
      expect(exec.calls.last.command, 'open');
    });

    test('headless only boots', () async {
      final exec = FakeCommandExec((_, _) => FakeCommandExec.ok());
      await IOSDeviceService(
        exec,
        pathExists: (_) => false,
      ).launchDevice(deviceId: udid, headless: true);

      expect(exec.calls.map((c) => c.command), ['xcrun']);
    });

    test('an already booted simulator counts as started', () async {
      await service(
        (command, _) => command == 'xcrun'
            ? FakeCommandExec.fail(
                'An error was encountered processing the command '
                    '(domain=com.apple.CoreSimulator.SimError, code=405):\n'
                    'Unable to boot device in current state: Booted\n',
                '',
                149,
              )
            : FakeCommandExec.ok(),
      ).launchDevice(deviceId: udid);
    });

    test('throws simctl\'s error when the boot fails', () async {
      await expectLater(
        service(
          (_, _) => FakeCommandExec.fail(
            'Invalid device or device pair: $udid\n',
            '',
            148,
          ),
        ).launchDevice(deviceId: udid),
        throwsA(
          isA<SimulatorLaunchException>()
              .having((e) => e.deviceId, 'deviceId', udid)
              .having(
                (e) => e.message,
                'message',
                'Invalid device or device pair: $udid',
              ),
        ),
      );
    });

    test('throws when the Simulator app does not open', () async {
      await expectLater(
        service(
          (command, _) => command == 'open'
              ? FakeCommandExec.fail('Unable to find application.')
              : FakeCommandExec.ok(),
        ).launchDevice(deviceId: udid),
        throwsA(
          isA<SimulatorLaunchException>().having(
            (e) => e.message,
            'message',
            'Booted, but the Simulator app did not open: '
                'Unable to find application.',
          ),
        ),
      );
    });

    test('throws when xcrun cannot run', () async {
      await expectLater(
        service(
          (_, _) => throw const ProcessException('xcrun', [], 'not found'),
        ).launchDevice(deviceId: udid),
        // Catchable as the common core type too.
        throwsA(isA<DeviceLaunchException>()),
      );
    });

    test('launchError falls back to stdout, then the exit code', () {
      expect(
        IOSDeviceService.launchError(FakeCommandExec.fail('', 'out\n', 3)),
        'out',
      );
      expect(
        IOSDeviceService.launchError(FakeCommandExec.fail('', '', 3)),
        'Exited with code 3',
      );
    });
  });

  group('command timeouts', () {
    test('listing simulators has a timeout', () async {
      if (!Platform.isMacOS) return;
      final exec = FakeCommandExec((_, _) => FakeCommandExec.ok('{}'));
      await IOSDeviceService(exec).getSimulators();

      expect(exec.calls.single.timeout, isNotNull);
    });

    test('devicectl writes to its own temp dir and removes it', () async {
      if (!Platform.isMacOS) return;
      String? outputPath;
      final exec = FakeCommandExec((_, args) {
        if (args.first != 'devicectl') return null;
        outputPath = args[args.indexOf('-j') + 1];
        File(outputPath!).writeAsStringSync('{"result": {"devices": []}}');
        return FakeCommandExec.ok();
      });
      final service = IOSDeviceService(
        exec,
        pathExists: (_) => false,
        listUsbmuxDevices: () async => null,
      );

      expect(await service.getPhysicalDevices(), isEmpty);
      expect(outputPath, isNot(endsWith('/ios_devices.json')));
      expect(File(outputPath!).parent.existsSync(), isFalse);
      expect(
        exec.calls
            .where((c) => c.arguments.first == 'devicectl')
            .single
            .timeout,
        isNotNull,
      );
    });
  });

  group('resolveSimulatorAppPath', () {
    const developerPath = '/Applications/Xcode.app/Contents/Developer';
    const deviceHub =
        '/Applications/Xcode.app/Contents/Applications/DeviceHub.app';
    const simulator =
        '/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app';

    test('prefers DeviceHub.app when it exists', () {
      expect(
        IOSDeviceService.resolveSimulatorAppPath(
          developerPath: developerPath,
          exists: (path) => path == deviceHub || path == simulator,
        ),
        deviceHub,
      );
    });

    test('falls back to Simulator.app when DeviceHub is absent', () {
      expect(
        IOSDeviceService.resolveSimulatorAppPath(
          developerPath: developerPath,
          exists: (path) => path == simulator,
        ),
        simulator,
      );
    });

    test('returns null when neither app exists', () {
      expect(
        IOSDeviceService.resolveSimulatorAppPath(
          developerPath: developerPath,
          exists: (_) => false,
        ),
        isNull,
      );
    });

    test('returns null when xcode-select path is missing', () {
      expect(
        IOSDeviceService.resolveSimulatorAppPath(
          developerPath: null,
          exists: (_) => true,
        ),
        isNull,
      );
      expect(
        IOSDeviceService.resolveSimulatorAppPath(
          developerPath: '',
          exists: (_) => true,
        ),
        isNull,
      );
    });
  });

  group('openSimulatorApp', () {
    const developerPath = '/Applications/Xcode.app/Contents/Developer\n';

    FakeCommandExec exec({
      String? xcodeSelectStdout,
      bool xcodeSelectOk = true,
    }) {
      return FakeCommandExec((command, _) {
        if (command == '/usr/bin/xcode-select') {
          if (!xcodeSelectOk) return FakeCommandExec.fail('xcode-select');
          return FakeCommandExec.ok(xcodeSelectStdout ?? developerPath);
        }
        if (command == 'open') return FakeCommandExec.ok();
        return FakeCommandExec.fail('unexpected $command');
      });
    }

    test(
      'opens DeviceHub.app without CurrentDeviceUDID on Xcode 27+',
      () async {
        final commandExec = exec();
        final service = IOSDeviceService(
          commandExec,
          pathExists: (path) => path.endsWith('DeviceHub.app'),
        );

        await service.openSimulatorApp('UDID-1');

        expect(commandExec.calls.last.command, 'open');
        expect(commandExec.calls.last.arguments, [
          '-a',
          '/Applications/Xcode.app/Contents/Applications/DeviceHub.app',
        ]);
      },
    );

    test(
      'opens Simulator.app with CurrentDeviceUDID when DeviceHub is absent',
      () async {
        final commandExec = exec();
        final service = IOSDeviceService(
          commandExec,
          pathExists: (path) => path.endsWith('Simulator.app'),
        );

        await service.openSimulatorApp('UDID-1');

        expect(commandExec.calls.last.arguments, [
          '-a',
          '/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app',
          '--args',
          '-CurrentDeviceUDID',
          'UDID-1',
        ]);
      },
    );

    test(
      'falls back to the Simulator app name when xcode-select fails',
      () async {
        final commandExec = exec(xcodeSelectOk: false);
        final service = IOSDeviceService(commandExec, pathExists: (_) => false);

        await service.openSimulatorApp('UDID-1');

        expect(commandExec.calls.last.arguments, [
          '-a',
          'Simulator',
          '--args',
          '-CurrentDeviceUDID',
          'UDID-1',
        ]);
      },
    );
  });

  group('listPhysicalDevicesArguments', () {
    test('filters to physical devices on Xcode 27+', () {
      expect(
        IOSDeviceService.listPhysicalDevicesArguments(
          outputPath: '/tmp/out.json',
          xcode27: true,
        ),
        [
          'devicectl',
          'list',
          'devices',
          '--filter',
          "Reality = 'physical'",
          '-j',
          '/tmp/out.json',
        ],
      );
    });

    test('omits the filter on older Xcode, where it matches nothing', () {
      expect(
        IOSDeviceService.listPhysicalDevicesArguments(
          outputPath: '/tmp/out.json',
          xcode27: false,
        ),
        ['devicectl', 'list', 'devices', '-j', '/tmp/out.json'],
      );
    });
  });

  group('platform guards', () {
    test('non-macOS returns empty/false without invoking commands', () async {
      // These guards short-circuit before touching CommandExec on non-macOS.
      final exec = FakeCommandExec((_, _) {
        throw StateError('command should not run on non-macOS');
      });
      final service = IOSDeviceService(exec, listUsbmuxDevices: () async => []);

      if (Platform.isMacOS) {
        // On macOS the guard does not apply; nothing to assert here.
        return;
      }

      expect(await service.getSimulators(), isEmpty);
      expect(await service.getPhysicalDevices(), isEmpty);
      expect(await service.isAvailable(), isFalse);
      expect(exec.calls, isEmpty);
    });
  });

  group('deleteSimulator', () {
    test('runs simctl delete and mirrors success', () async {
      final exec = FakeCommandExec((_, _) => FakeCommandExec.ok());

      final ok = await IOSDeviceService(exec).deleteSimulator(deviceId: 'U1');

      expect(ok, isTrue);
      expect(exec.calls.single.command, 'xcrun');
      expect(exec.calls.single.arguments, ['simctl', 'delete', 'U1']);
    });

    test('false when simctl fails', () async {
      final exec = FakeCommandExec((_, _) => FakeCommandExec.fail());

      expect(
        await IOSDeviceService(exec).deleteSimulator(deviceId: 'U1'),
        isFalse,
      );
    });
  });
}
