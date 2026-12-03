import 'package:simutil_adb/simutil_adb.dart';
import 'package:simutil_apple/simutil_apple.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_harmony/simutil_harmony.dart';
import 'package:simutil_plugins/simutil_plugins.dart';
import 'package:simutil_shared/simutil_shared.dart';

/// Wires the TUI's services (core exec, adb, Apple, settings, plugins).
class ServiceLocator {
  ServiceLocator._();

  static final ServiceLocator _instance = ServiceLocator._();

  /// Shared locator instance.
  static ServiceLocator get instance => _instance;

  /// Background isolate that runs shell commands.
  late final IsolateRunner isolateRunner = IsolateRunner();

  /// [CommandExec] that delegates to [isolateRunner] off the UI isolate.
  // Keep the isolate: `CommandExec()` on the UI isolate was tried and
  // froze the TUI during device refreshes.
  late final CommandExec commandExec = CommandExec.isolate(isolateRunner);

  /// Android emulators and hardware via adb.
  late final AndroidDeviceService adbService = AndroidDeviceService(
    commandExec,
  );

  /// Apple simulators and hardware via simctl/devicectl.
  late final IOSDeviceService simctlService = IOSDeviceService(commandExec);

  /// HarmonyOS emulators and hardware via hdc and the DevEco Emulator CLI.
  late final HarmonyDeviceService harmonyService = HarmonyDeviceService(
    commandExec,
  );

  /// Theme and last-selected-device scalars.
  late final SettingsService settingsService = SettingsService(commandExec);

  /// First-run / changelog version state.
  late final AppStateService appStateService = AppStateService();

  /// Daily new-release check, cached in [appStateService].
  late final UpdateChecker updateChecker = UpdateChecker(
    appState: appStateService,
  );

  /// mDNS watcher for wireless ADB pairing.
  late final WifiDiscoveryService wifiDiscoveryService =
      MdnsWifiDiscoveryService();

  /// Pairs and connects devices over Wi-Fi (pairing code and QR).
  late final AdbWirelessPairing wirelessPairing = AdbWirelessPairing(
    adbService,
    wifiDiscoveryService,
  );

  /// Reads the YAML plugin catalog from `~/.simutil/settings.yaml`.
  final PluginCatalogLoader pluginCatalogLoader = loadPluginCatalog;

  /// Launches plugin commands as external processes.
  late final PluginRunner pluginRunner = PluginRunner(commandExec);

  /// Xcode Derived Data size/clear.
  late final XcodeCacheService xcodeCacheService = XcodeCacheService(
    commandExec,
  );

  /// Starts [isolateRunner].
  Future<void> init() async => isolateRunner.init();

  /// Stops [isolateRunner].
  Future<void> dispose() async => isolateRunner.dispose();
}
