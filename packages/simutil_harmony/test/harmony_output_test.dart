import 'package:simutil_harmony/simutil_harmony.dart';
import 'package:test/test.dart';

void main() {
  group('HdcTarget.parse', () {
    test('parses verbose target rows with tab separators', () {
      final targets = HdcTarget.parse(
        '127.0.0.1:5555\t\tTCP\tOffline\tlocalhost\thdc\n'
        '192.168.31.9:40817\t\tTCP\tConnected\tlocalhost\thdc\n',
      );

      expect(targets, hasLength(2));
      expect(targets[0].id, '127.0.0.1:5555');
      expect(targets[0].connected, isFalse);
      expect(targets[0].isLocalEmulator, isTrue);
      expect(targets[0].state, 'Offline');
      expect(targets[1].id, '192.168.31.9:40817');
      expect(targets[1].connected, isTrue);
      expect(targets[1].isLocalEmulator, isFalse);
      expect(targets[1].transport, 'TCP');
    });

    test('parses plain keys as connected', () {
      final targets = HdcTarget.parse('FMR0223C1300082C\n');

      expect(targets.single.id, 'FMR0223C1300082C');
      expect(targets.single.connected, isTrue);
      expect(targets.single.state, 'Connected');
    });

    test('ignores empty output and the empty marker', () {
      expect(HdcTarget.parse(''), isEmpty);
      expect(HdcTarget.parse('[Empty]\n'), isEmpty);
      expect(HdcTarget.parse(' \n\n'), isEmpty);
    });
  });

  group('HarmonyEmulatorInstance.parseList', () {
    test('parses the emulator JSON array', () {
      final instances = HarmonyEmulatorInstance.parseList('''
        [
          {
            "name": "Mate 90 Pro",
            "deviceType": "phone",
            "os.osVersion": "HarmonyOS 7.0.0(26.0.1)",
            "os.apiVersion": "26.0.1",
            "instancePath": "/Users/me/.Huawei/Emulator/deployed/Mate 90 Pro",
            "imageRoot": "/Users/me/Library/Huawei/Sdk",
            "isRunning": "false",
            "hw.lcd.single.width": "1280",
            "hw.lcd.single.height": "2832"
          }
        ]
      ''');

      final instance = instances.single;
      expect(instance.name, 'Mate 90 Pro');
      expect(instance.deviceType, 'phone');
      expect(instance.osVersion, 'HarmonyOS 7.0.0(26.0.1)');
      expect(instance.apiVersion, '26.0.1');
      expect(instance.isRunning, isFalse);
      expect(instance.screenWidth, 1280);
      expect(instance.screenHeight, 2832);
      expect(instance.toDevice().os.name, 'harmony');
      expect(instance.toDevice().state.label, 'Shutdown');
    });

    test('an emulator with unknown widths exposes nulls', () {
      final instances = HarmonyEmulatorInstance.parseList(
        '[{"name":"X","isRunning":"true","hw.lcd.double.width":"2340"}]',
      );
      expect(instances.single.screenWidth, 2340);
      expect(instances.single.screenHeight, isNull);
      expect(instances.single.toDevice().state.label, 'Booted');
    });

    test('returns empty for non-JSON tool output', () {
      expect(HarmonyEmulatorInstance.parseList('license needed'), isEmpty);
      expect(HarmonyEmulatorInstance.parseList(''), isEmpty);
    });
  });

  group('parseHarmonyLayout', () {
    const layout = '''
    {
      "attributes": {"bounds": "[0,0][1320,2232]", "id": "", "text": ""},
      "children": [
        {
          "attributes": {
            "bounds": "[0,126][1320,2232]",
            "id": "ScreenLockRootComponent",
            "text": "",
            "type": "Stack",
            "visible": "true"
          },
          "children": [
            {
              "attributes": {
                "bounds": "[100,200][500,300]",
                "id": "ok_button",
                "text": "OK",
                "type": "Button",
                "visible": "true"
              },
              "children": []
            },
            {
              "attributes": {
                "bounds": "[0,0][0,0]",
                "id": "hidden",
                "text": "invisible",
                "visible": "false"
              },
              "children": []
            }
          ]
        }
      ]
    }
    ''';

    test('normalizes elements to the root bounds', () {
      final parsed = parseHarmonyLayout(layout);

      expect(parsed.width, 1320);
      expect(parsed.height, 2232);
      expect(parsed.elements, hasLength(2));
      final button = parsed.elements.firstWhere((e) => e.id == 'ok_button');
      expect(button.label, 'OK');
      expect(button.role, 'Button');
      expect(button.handle, (300, 250));
      expect(button.centerX, closeTo(300 / 1320, 1e-9));
      expect(button.centerY, closeTo(250 / 2232, 1e-9));
    });

    test('skips invisible nodes', () {
      final parsed = parseHarmonyLayout(layout);
      expect(parsed.elements.any((e) => e.id == 'hidden'), isFalse);
    });

    test('throws without root bounds', () {
      expect(
        () => parseHarmonyLayout('{"attributes":{}}'),
        throwsFormatException,
      );
      expect(() => parseHarmonyLayout('nope'), throwsFormatException);
    });
  });
}
