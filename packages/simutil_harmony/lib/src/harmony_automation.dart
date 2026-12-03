import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_harmony/src/harmony_device_service.dart';

/// [DeviceAutomation] for HarmonyOS devices and emulators through hdc:
/// `install` installs a `.hap`, `aa start` launches, `uitest uiInput`
/// types, and `uitest dumpLayout` reads the accessibility tree.
abstract interface class HarmonyAutomation implements DeviceAutomation {
  /// Delegates shell work to [service] (`hdc`).
  factory HarmonyAutomation(HarmonyDeviceService service) = _HarmonyAutomation;
}

class _HarmonyAutomation implements HarmonyAutomation {
  _HarmonyAutomation(this._service);

  final HarmonyDeviceService _service;

  @override
  Future<void> install(Device device, String path) =>
      _service.install(deviceId: device.id, path: path);

  @override
  Future<void> launch(
    Device device,
    String appId, {
    bool clearState = false,
  }) async {
    if (clearState) {
      final stopped = await _service.shell(device.id, [
        'aa',
        'force-stop',
        appId,
      ]);
      if (!_ok(stopped)) {
        throw StateError(
          'Could not stop $appId on ${device.name}: ${_output(stopped)}',
        );
      }
    }
    final result = await _service.shell(device.id, [
      'aa',
      'start',
      '-b',
      appId,
    ]);
    if (!_ok(result) ||
        RegExp('fail|error', caseSensitive: false).hasMatch(_output(result))) {
      throw StateError(
        'Could not launch $appId on ${device.name}: ${_output(result)}',
      );
    }
  }

  @override
  Future<void> typeText(Device device, String text) =>
      _service.inputText(device.id, text);

  @override
  Future<List<UiElement>> elements(Device device) =>
      _service.elements(device.id);

  @override
  Future<bool> tapElement(Device device, UiElement element) async {
    if (element.handle case (final int x, final int y)) {
      await _service.tap(device.id, x, y);
      return true;
    }
    final (width, height) = await _service.screenSize(device.id);
    await _service.tap(
      device.id,
      (element.centerX * width).round(),
      (element.centerY * height).round(),
    );
    return true;
  }

  static bool _ok(CommandResult result) => result.success;

  static String _output(CommandResult result) =>
      '${result.stdout}${result.stderr}'.trim();
}
