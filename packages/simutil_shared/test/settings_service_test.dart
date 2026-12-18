import 'dart:io';

import 'package:simutil_shared/simutil_shared.dart';
import 'package:test/test.dart';

import 'package:simutil_core/testing.dart';
import 'package:simutil_plugins/simutil_plugins.dart';

void main() {
  late Directory dir;
  late String settingsPath;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('simutil_settings_');
    settingsPath = '${dir.path}/nested/settings.yaml';
  });

  tearDown(() {
    dir.deleteSync(recursive: true);
  });

  SettingsService service() => SettingsService(
    FakeCommandExec((_, _) => FakeCommandExec.ok()),
    settingsFilePath: settingsPath,
  );

  test('load creates a default settings file when missing', () async {
    final settings = await service().load();

    expect(settings.themeName, 'dark');
    expect(settings.lastSelectedDeviceId, isNull);
    expect(File(settingsPath).existsSync(), isTrue);
  });

  test('a file starting with --- stays one YAML document', () async {
    File(settingsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        '# mine\n---\nplugins:\n  - name: Foo\n    command: foo\n',
      );

    final settings = await service().load();
    final content = File(settingsPath).readAsStringSync();

    expect(settings.themeName, 'dark');
    expect(content, startsWith('# mine\n---\ntheme: dark\n'));
    // Still one document: the plugins section parses.
    expect(
      PluginCatalog.parse(content).warnings,
      isNot(contains(startsWith('Invalid YAML'))),
    );
  });

  test('--- with a comment or after a directive still counts', () async {
    for (final head in ['--- # mine\n', '%YAML 1.2\n---\n']) {
      File(settingsPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('${head}plugins:\n  - name: Foo\n');

      await service().load();

      expect(
        File(settingsPath).readAsStringSync(),
        startsWith('${head}theme: dark\n'),
      );
    }
  });

  test('load parses theme and last_selected_device_id', () async {
    File(settingsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'theme: light\nlast_selected_device_id: emulator-5554\n',
      );

    final settings = await service().load();

    expect(settings.themeName, 'light');
    expect(settings.lastSelectedDeviceId, 'emulator-5554');
  });

  test('save then load round-trips values', () async {
    await service().save(
      const AppSettings(themeName: 'light', lastSelectedDeviceId: 'dev-1'),
    );

    final settings = await service().load();

    expect(settings.themeName, 'light');
    expect(settings.lastSelectedDeviceId, 'dev-1');
  });

  test('save writes null device id as YAML null', () async {
    await service().save(const AppSettings());

    final settings = await service().load();

    expect(settings.lastSelectedDeviceId, isNull);
  });

  test('update applies the updater and persists the result', () async {
    await service().save(const AppSettings(themeName: 'dark'));

    final updated = await service().update(
      (s) => s.copyWith(themeName: 'light', lastSelectedDeviceId: 'dev-2'),
    );

    expect(updated.themeName, 'light');
    expect(updated.lastSelectedDeviceId, 'dev-2');

    final reloaded = await service().load();
    expect(reloaded.themeName, 'light');
    expect(reloaded.lastSelectedDeviceId, 'dev-2');
  });

  test('malformed yaml falls back to default settings', () async {
    File(settingsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('this: is: not: valid: yaml: ::::');

    final settings = await service().load();

    expect(settings.themeName, 'dark');
    expect(settings.lastSelectedDeviceId, isNull);
  });

  test('configFilePath returns the injected path', () {
    expect(service().configFilePath, settingsPath);
  });

  test('save preserves plugins block and comments', () async {
    File(settingsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('''
# Simutil configuration
theme: dark
last_selected_device_id: ~

# My plugins
plugins:
  - id: custom
    label: Custom
    commands:
      - id: run
        label: Run
        command: echo
''');

    await service().save(
      const AppSettings(themeName: 'light', lastSelectedDeviceId: 'dev-1'),
    );

    final content = File(settingsPath).readAsStringSync();
    expect(content, contains('theme: light'));
    expect(content, contains('last_selected_device_id: dev-1'));
    expect(content, contains('# My plugins'));
    expect(content, contains('id: custom'));
  });

  test('load inserts app keys into a plugins-only file', () async {
    await ensurePluginsSection(settingsPath);

    await service().load();

    final content = File(settingsPath).readAsStringSync();
    expect(content, startsWith('# Simutil configuration'));
    expect(content, contains('theme: dark'));
    expect(content, contains('id: scrcpy'));
  });

  test('plugins section is appended after app keys', () async {
    await service().load();
    await ensurePluginsSection(settingsPath);

    final content = File(settingsPath).readAsStringSync();
    expect(
      content.indexOf('theme: dark'),
      lessThan(content.indexOf('plugins:')),
    );
    expect((await service().load()).themeName, 'dark');
  });

  test('load keeps an existing theme when the device key is missing', () async {
    File(settingsPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('theme: light\n');

    final settings = await service().load();

    expect(settings.themeName, 'light');
    final content = File(settingsPath).readAsStringSync();
    expect(content, 'theme: light\nlast_selected_device_id: ~\n');
  });
}
