import 'dart:async';
import 'dart:developer';
import 'dart:io';

import 'package:simutil/src/version.dart';
import 'package:nocterm/nocterm.dart';
import 'package:simutil/src/tui/components/android_launch_dialog.dart';
import 'package:simutil/src/tui/components/app_header.dart';
import 'package:simutil/src/tui/components/app_status_bar.dart';
import 'package:simutil/src/tui/components/changelog_dialog.dart';
import 'package:simutil/src/tui/components/confirm_dialog.dart';
import 'package:simutil/src/tui/components/device_detail_panel.dart';
import 'package:simutil/src/tui/components/device_list_component.dart';
import 'package:simutil/src/tui/components/error_dialog.dart';
import 'package:simutil/src/tui/components/input_dialog.dart';
import 'package:simutil/src/tui/components/simutil_theme.dart';
import 'package:simutil/src/tui/components/success_dialog.dart';
import 'package:simutil/src/tui/components/welcome_dialog.dart';
import 'package:simutil/src/tui/service_locator.dart';
import 'package:simutil_shared/simutil_shared.dart';
import 'package:simutil/src/tui/dialogs/adb_tools/adb_tools_dialog.dart';
import 'package:simutil/src/tui/dialogs/adb_tools/qr_connect_dialog.dart';
import 'package:simutil/src/tui/dialogs/adb_tools/wireless_pairing/wireless_pairing_dialog.dart';
import 'package:simutil/src/tui/dialogs/logcat/logcat_dialog.dart';
import 'package:simutil/src/tui/dialogs/registry/command_menu_dialog.dart';
import 'package:simutil/src/tui/dialogs/registry/plugin_menu_dialog.dart';
import 'package:simutil/src/tui/dialogs/xcode_tools/xcode_tools_dialog.dart';
import 'package:simutil/src/tui/utils/int_extension.dart';
import 'package:simutil_adb/simutil_adb.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_plugins/simutil_plugins.dart';

/// Root Nocterm component for the simutil TUI.
class SimutilTuiApp extends StatefulComponent {
  /// Creates the main application widget.
  const SimutilTuiApp({super.key});

  @override
  State<SimutilTuiApp> createState() => _SimutilTuiAppState();
}

class _SimutilTuiAppState extends State<SimutilTuiApp> {
  static const _refreshTimeout = Duration(seconds: 15);

  final _di = ServiceLocator.instance;

  AppSettings _settings = const AppSettings();
  PluginCatalog _plugins = const PluginCatalog([]);
  TuiThemeData _themeData = TuiThemeData.dark;

  List<Device> _androidDevices = [];
  List<Device> _androidEmulators = [];
  List<Device> _iosSimulators = [];
  List<Device> _iosDevices = [];

  bool _loadingAndroidDevices = true;
  bool _loadingAndroidEmulators = true;
  bool _loadingIosSimulators = true;
  bool _loadingIosDevices = true;
  bool _isRefreshing = false;

  String _statusMessage = 'Loading devices…';

  UpdateInfo? _update;

  int _androidDeviceSelectedIndex = 0;
  int _androidEmulatorSelectedIndex = 0;
  int _iosSimulatorSelectedIndex = 0;
  int _iosDeviceSelectedInded = 0;

  /// Active panel: 'android' | 'ios' | 'android-emulators' | 'ios-simulators'
  String _focusKey = 'android';

  List<String> focusPanelScopes = [
    'android',
    'android-emulators',
    'ios',
    'ios-simulators',
  ];

  DeviceChangeWatcher? _deviceWatcher;

  @override
  void initState() {
    super.initState();
    _initApp();
  }

  Future<void> _initApp() async {
    await _di.init();
    // Sequential on purpose: both seed ~/.simutil/settings.yaml with their own
    // read → merge → write, so running them concurrently can drop keys.
    await _loadSettings();
    await _loadPlugins();
    await _refreshDevices();
    _showPluginWarnings();
    _watchDevices();
    await _checkFirstRunOrChangelog();
    await _checkForUpdate();
  }

  Future<void> _checkForUpdate() async {
    final update = await _di.updateChecker.check(packageVersion);
    if (!mounted || update == null) return;
    setState(() => _update = update);
  }

  Future<void> _loadPlugins() async {
    final catalog = await _di.pluginCatalogLoader();
    if (!mounted) return;
    setState(() => _plugins = catalog);
  }

  /// Shown after the first device refresh, which resets the status bar.
  void _showPluginWarnings() {
    if (!mounted || _plugins.warnings.isEmpty) return;
    setState(
      () => _statusMessage = 'Plugin config: ${_plugins.warnings.first}',
    );
  }

  Future<void> _checkFirstRunOrChangelog() async {
    final state = await _di.appStateService.load();
    final lastSeen = state.lastSeenVersion;
    if (lastSeen == null) {
      await showWelcomeDialog(context: context);
    } else if (lastSeen != packageVersion) {
      final entry = changelogEntryForVersion(packageVersion);
      if (entry == null) return;
      await showChangelogDialog(context: context, entries: [entry]);
    } else {
      return;
    }
    await _di.appStateService.update(
      (state) => state.copyWith(lastSeenVersion: packageVersion),
    );
  }

  /// Reloads when adb / CoreSimulator / usbmuxd report a change instead of
  /// polling (slow fallback reload inside [DeviceChangeWatcher]).
  void _watchDevices() {
    _deviceWatcher = DeviceChangeWatcher([
      _di.adbService,
      if (Platform.isMacOS) _di.simctlService,
    ], () => _refreshDevices(silent: true))..start();
  }

  Future<void> _loadSettings() async {
    final settings = await _di.settingsService.load();
    setState(() {
      _settings = settings;
      _themeData = SimutilTheme.resolveTheme(settings.themeName);
    });
  }

  @override
  void dispose() {
    unawaited(_deviceWatcher?.stop());
    _deviceWatcher = null;
    _di.dispose();
    super.dispose();
  }

  Future<void> _refreshDevices({bool silent = false}) async {
    if (_isRefreshing) return;
    _isRefreshing = true;

    if (!silent) {
      setState(() {
        _loadingAndroidDevices = true;
        _loadingAndroidEmulators = true;
        _loadingIosSimulators = true;
        _loadingIosDevices = true;
        _statusMessage = 'Refreshing devices...';
      });
    }

    try {
      final shouldLoadIos = Platform.isMacOS;
      final androidDevices = await _loadDevicesWithTimeout(
        label: 'Android devices',
        silent: silent,
        loader: _di.adbService.getPhysicalDevices,
      );
      final androidEmulators = await _loadDevicesWithTimeout(
        label: 'Android emulators',
        silent: silent,
        loader: _di.adbService.getSimulators,
      );
      final iosSimulators = shouldLoadIos
          ? await _loadDevicesWithTimeout(
              label: 'iOS simulators',
              silent: silent,
              loader: _di.simctlService.getSimulators,
            )
          : <Device>[];
      final iosDevices = shouldLoadIos
          ? await _loadDevicesWithTimeout(
              label: 'iOS devices',
              silent: silent,
              loader: _di.simctlService.getPhysicalDevices,
            )
          : <Device>[];

      setState(() {
        _androidDevices = androidDevices;
        _androidEmulators = androidEmulators;
        _iosSimulators = iosSimulators;
        _iosDevices = iosDevices;
        _loadingAndroidDevices = false;
        _loadingAndroidEmulators = false;
        _loadingIosSimulators = false;
        _loadingIosDevices = false;
        // Make sure index in range
        _androidDeviceSelectedIndex = _androidDevices.isEmpty
            ? 0
            : _androidDeviceSelectedIndex.clamp(0, _androidDevices.length - 1);
        _androidEmulatorSelectedIndex = _androidEmulators.isEmpty
            ? 0
            : _androidEmulatorSelectedIndex.clamp(
                0,
                _androidEmulators.length - 1,
              );
        _iosDeviceSelectedInded = _iosDevices.isEmpty
            ? 0
            : _iosDeviceSelectedInded.clamp(0, _iosDevices.length - 1);
        _iosSimulatorSelectedIndex = _iosSimulators.isEmpty
            ? 0
            : _iosSimulatorSelectedIndex.clamp(0, _iosSimulators.length - 1);
        // By default always keep focus on simulators / emulator list
        final hasAndroidDevices = _androidDevices.isNotEmpty;
        final hasIosDevices = _iosDevices.isNotEmpty;

        final isFocusingOnEmptyAndroidDevicesPanel =
            _focusKey == 'android' && !hasAndroidDevices;
        final isFocusingOnEmptyIosDevicesPanel =
            _focusKey == 'ios' && !hasIosDevices;

        final isFocusingOnEmptyPhysicalDevicesPanel =
            isFocusingOnEmptyAndroidDevicesPanel ||
            isFocusingOnEmptyIosDevicesPanel;

        if (isFocusingOnEmptyPhysicalDevicesPanel) {
          _focusKey = 'android-emulators';
          _statusMessage = _buildIdleStatusMessage();
        }
        focusPanelScopes = [
          if (hasAndroidDevices) 'android',
          'android-emulators',
          if (hasIosDevices) 'ios',
          'ios-simulators',
        ];

        _statusMessage = _buildIdleStatusMessage();
      });
    } finally {
      _isRefreshing = false;
    }
  }

  Future<List<Device>> _loadDevicesWithTimeout({
    required String label,
    required bool silent,
    required Future<List<Device>> Function() loader,
  }) async {
    try {
      if (!silent) {
        setState(() {
          _statusMessage = 'Refreshing $label...';
        });
      }
      return await loader().timeout(_refreshTimeout);
    } on TimeoutException {
      log('Timed out while loading $label after $_refreshTimeout');
      if (!silent) {
        setState(() {
          _statusMessage = 'Timed out while refreshing $label';
        });
      }
      return <Device>[];
    } catch (e, st) {
      log('Failed to load $label: $e\n$st');
      if (!silent) {
        setState(() {
          _statusMessage = 'Failed to refresh $label';
        });
      }
      return <Device>[];
    }
  }

  String _buildIdleStatusMessage() {
    return switch (_focusKey) {
      'android' => _buildIdleStatusMessageForAndroidDevices(),
      'android-emulators' => _buildIdleStatusMessageForAndroidEmulators(),
      'ios' => _buildIdleStatusMessageForIos(),
      'ios-simulators' => _buildIdleStatusMessageForIosSimulators(),
      _ => _buildIdleStatusMessageForIosSimulators(),
    };
  }

  String _buildIdleStatusMessageForIosSimulators() {
    if (_iosSimulators.isEmpty) {
      return _joinStatusHints([
        'Edit config: e',
        'ADB Tools: n',
        if (Platform.isMacOS) 'Xcode Tools: x',
        'Refresh: r',
        'Switch: <tab>',
        'Quit: q',
      ]);
    }
    final device = _iosSimulators[_iosSimulatorSelectedIndex];
    return _joinStatusHints([
      'Launch: <space> or <enter>',
      if (device.isRunning) 'Shutdown: t',
      if (!device.isRunning) 'Wipe data: d',
      if (!device.isRunning) 'Delete: D',
      'Plugins: p',
      'Edit config: e',
      'ADB Tools: n',
      if (Platform.isMacOS) 'Xcode Tools: x',
      'Refresh: r',
      'Switch: <tab>',
      'Quit: q',
    ]);
  }

  String _buildIdleStatusMessageForIos() {
    return _joinStatusHints([
      'Plugins: p',
      'Edit config: e',
      'ADB Tools: n',
      if (Platform.isMacOS) 'Xcode Tools: x',
      'Refresh: r',
      'Switch: <tab>',
      'Quit: q',
    ]);
  }

  String _buildIdleStatusMessageForAndroidEmulators() {
    if (_androidEmulators.isEmpty) {
      return _joinStatusHints([
        'Edit config: e',
        'ADB Tools: n',
        if (Platform.isMacOS) 'Xcode Tools: x',
        'Refresh: r',
        'Switch: <tab>',
        'Quit: q',
      ]);
    }
    final device = _androidEmulators[_androidEmulatorSelectedIndex];
    return _joinStatusHints([
      'Launch: <space>',
      'Launch with option: <enter>',
      if (device.isRunning) 'Shutdown: t',
      if (device.isRunning) 'Logcat: l',
      if (!device.isRunning) 'Wipe data: d',
      if (!device.isRunning) 'Delete: D',
      'Plugins: p',
      'Edit config: e',
      'ADB Tools: n',
      if (Platform.isMacOS) 'Xcode Tools: x',
      'Refresh: r',
      'Switch: <tab>',
      'Quit: q',
    ]);
  }

  String _buildIdleStatusMessageForAndroidDevices() {
    return _joinStatusHints([
      'Plugins: p',
      'Logcat: l',
      'Edit config: e',
      'ADB Tools: n',
      if (Platform.isMacOS) 'Xcode Tools: x',
      'Refresh: r',
      'Switch: <tab>',
      'Quit: q',
    ]);
  }

  String _joinStatusHints(List<String> parts) => parts.join(' | ');

  Device? get _currentSelectedDevice {
    if (_focusKey == 'android' && _androidDevices.isNotEmpty) {
      return _androidDevices[_androidDeviceSelectedIndex];
    }
    if (_focusKey == 'android-emulators' && _androidEmulators.isNotEmpty) {
      return _androidEmulators[_androidEmulatorSelectedIndex];
    }
    if (_focusKey == 'ios' && _iosDevices.isNotEmpty) {
      return _iosDevices[_iosDeviceSelectedInded];
    }
    if (_focusKey == 'ios-simulators' && _iosSimulators.isNotEmpty) {
      return _iosSimulators[_iosSimulatorSelectedIndex];
    }
    return null;
  }

  bool _handleGlobalKey(KeyboardEvent event) {
    switch (event.logicalKey) {
      case LogicalKey.tab || LogicalKey.arrowRight:
        setState(() {
          final currentIndex = focusPanelScopes.indexOf(_focusKey);
          final nextIndex = (currentIndex + 1) % focusPanelScopes.length;
          _focusKey = focusPanelScopes[nextIndex];
          _statusMessage = _buildIdleStatusMessage();
        });
        return true;
      case LogicalKey.arrowLeft:
        setState(() {
          final currentIndex = focusPanelScopes.indexOf(_focusKey);
          final nextIndex = currentIndex == 0
              ? focusPanelScopes.length - 1
              : (currentIndex - 1) % focusPanelScopes.length;
          _focusKey = focusPanelScopes[nextIndex];
          _statusMessage = _buildIdleStatusMessage();
        });
        return true;
      case LogicalKey.keyR:
        _refreshDevices();
        return true;
      case LogicalKey.keyN:
        _showAdbTools();
        return true;
      case LogicalKey.keyP:
        _showPluginMenu();
        return true;
      case LogicalKey.keyE:
        _openSettingsFile();
        return true;
      case LogicalKey.keyX:
        if (!Platform.isMacOS) return false;
        _showXcodeTools();
        return true;
      case LogicalKey.keyQ:
        // On Linux/SSH we restore the terminal from a parent supervisor process
        // after the TUI child exits, so here we want the child to terminate
        // promptly instead of only stopping the Nocterm event loop.
        shutdownApp();
        return true;
      default:
        final character = event.character;
        if (character != null &&
            character.length == 1 &&
            !event.modifiers.hasAnyModifier) {
          return _handlePluginShortcut(character);
        }
        return false;
    }
  }

  Future<void> _showAdbTools() async {
    final option = await showAdbToolsDialog(context);
    if (option == null) return;

    switch (option) {
      case AdbToolOption.connectViaIp:
        await _handleAdbConnect();
        break;
      case AdbToolOption.pairWithPairingCode:
        await _handleWirelessPairing();
        break;
      case AdbToolOption.pairWithQrCode:
        await _handleQrConnect();
        break;
    }
  }

  Future<void> _showXcodeTools() async {
    // Only wired from the macOS key binding; keep a hard guard for safety.
    if (!Platform.isMacOS) return;

    final option = await showXcodeToolsDialog(context);
    if (option == null) return;

    switch (option) {
      case XcodeToolOption.clearDerivedData:
        await _clearDerivedData();
    }
  }

  Future<void> _clearDerivedData() async {
    final service = _di.xcodeCacheService;
    final path = service.derivedDataPath;
    if (path == null) {
      if (!mounted) return;
      await showErrorDialog(
        context,
        title: 'Clear Failed',
        message:
            'Home directory is unavailable (set HOME or pass homeDirectory)',
      );
      setState(() => _statusMessage = 'Failed to clear Derived Data');
      return;
    }

    setState(() => _statusMessage = 'Measuring Derived Data…');
    final sizeBytes = await service.getDerivedDataSizeBytes();
    final sizeLabel = sizeBytes == null
        ? 'unknown size'
        : sizeBytes.formatBytes;

    if (!mounted) return;

    final confirmed = await showConfirmDialog(
      context: context,
      title: 'Clear Derived Data',
      message:
          'Delete all of'
          ' $path'
          ' ($sizeLabel)\n\n'
          ' Xcode may rebuild indexes on next open.\n'
          ' Close Xcode first for the cleanest result.',
    );
    if (!confirmed) {
      setState(() => _statusMessage = _buildIdleStatusMessage());
      return;
    }

    setState(() => _statusMessage = 'Clearing Derived Data…');
    final result = await service.clearDerivedData();
    if (!mounted) return;

    if (result.success) {
      await showSuccessDialog(
        context: context,
        title: 'Derived Data Cleared',
        message: result.message,
      );
      setState(() => _statusMessage = result.message);
    } else {
      await showErrorDialog(
        context,
        title: 'Clear Failed',
        message: result.message,
      );
      setState(() => _statusMessage = 'Failed to clear Derived Data');
    }
  }

  Future<void> _handleAdbConnect() async {
    final host = await showInputDialog(
      context: context,
      title: 'ADB Connect',
      label: 'Enter device IP:Port',
      hint: 'e.g., 192.168.1.100:5555',
    );

    if (host == null || host.isEmpty) return;

    setState(() => _statusMessage = 'Connecting to $host…');

    final result = await _di.adbService.connectDevice(host);

    if (result.success) {
      await showSuccessDialog(
        context: context,
        title: 'Connected',
        message: result.message,
      );
      await _refreshDevices();
    } else {
      await showErrorDialog(
        context,
        title: 'Connection Failed',
        message: result.message,
      );
      setState(() => _statusMessage = 'Connection failed');
    }
  }

  Future<void> _handleWirelessPairing() async {
    final request = await showWirelessConnectDialog(
      context: context,
      discoveryService: _di.wifiDiscoveryService,
    );

    if (request == null) return;

    final code = request.pairingCode;
    setState(
      () => _statusMessage = code == null
          ? 'Connecting to ${request.host}…'
          : 'Pairing with ${request.host}…',
    );
    // Pairing alone leaves the device unconnected; connect right after.
    final result = code == null
        ? await _di.adbService.connectDevice(request.host)
        : await _di.wirelessPairing.pairAndConnect(request.host, code);
    await _showConnectResult(result);
  }

  Future<void> _handleQrConnect() async {
    final result = await showQrConnectDialog(
      context,
      pairing: _di.wirelessPairing,
    );
    if (result != null) await _showConnectResult(result);
  }

  Future<void> _showConnectResult(AdbConnectResult result) async {
    if (!mounted) return;
    if (!result.success) {
      await showErrorDialog(
        context,
        title: 'Connection Failed',
        message: result.message,
      );
      setState(() => _statusMessage = 'Connection failed');
      return;
    }
    await showSuccessDialog(
      context: context,
      title: 'Connected',
      message: result.message,
    );
    await _refreshDevices();
  }

  Future<void> _onDeviceDefaultLaunch(Device device) async {
    try {
      if (device.type.isPhysical) return;
      setState(() => _statusMessage = 'Launching ${device.name}…');
      switch (device.os) {
        case DeviceOs.android:
          await _di.adbService.launchDevice(
            deviceId: device.id,
            additionalArgs: AndroidQuickLaunchOption.normal.args,
          );
        case DeviceOs.ios:
          await _di.simctlService.launchDevice(deviceId: device.id);
        case DeviceOs.harmony:
          await _di.harmonyService.launchDevice(deviceId: device.id);
      }
      setState(() => _statusMessage = '${device.name} launched!');
      Future.delayed(
        kReloadAfterActionInterval,
        () => _refreshDevices(silent: true),
      );
    } catch (e) {
      setState(() => _statusMessage = 'Failed to launch ${device.name}: $e');
    }
  }

  Future<void> _onDeviceShowOptions(Device device) async {
    try {
      switch (device.os) {
        case DeviceOs.android:
          final option = await showLaunchDialog(
            context: context,
            device: device,
          );
          if (option != null) {
            setState(() => _statusMessage = 'Launching ${device.name}…');
            await _di.adbService.launchDevice(
              deviceId: device.id,
              additionalArgs: option.args,
            );
            setState(() => _statusMessage = '${device.name} launched!');
            Future.delayed(
              kReloadAfterActionInterval,
              () => _refreshDevices(silent: true),
            );
          }
        case DeviceOs.ios || DeviceOs.harmony:
          await _onDeviceDefaultLaunch(device);
      }
    } catch (e) {
      setState(() => _statusMessage = 'Failed to launch ${device.name}: $e');
    }
  }

  Future<void> _onDeviceShutdownRequested(Device device) async {
    try {
      if (device.type.isPhysical || !device.isRunning) return;
      setState(() => _statusMessage = 'Shutting down ${device.name}…');
      switch (device.os) {
        case DeviceOs.android:
          await _di.adbService.shutdownSimulator(deviceId: device.id);
        case DeviceOs.ios:
          await _di.simctlService.shutdownSimulator(deviceId: device.id);
        case DeviceOs.harmony:
          await _di.harmonyService.shutdownSimulator(deviceId: device.id);
      }
      setState(() => _statusMessage = '${device.name} shut down!');
      Future.delayed(
        kReloadAfterActionInterval,
        () => _refreshDevices(silent: true),
      );
    } catch (e) {
      setState(() => _statusMessage = 'Failed to shut down ${device.name}: $e');
    }
  }

  Future<void> _onDeviceWipeRequested(Device device) => _confirmAndRun(
    device,
    title: 'Wipe Data',
    message:
        'Erase all apps, settings and snapshots of ${device.name}?\n\n'
        ' This cannot be undone.',
    verb: 'wipe',
    progress: 'Wiping',
    done: 'wiped',
    action: (service) => service.wipeData(deviceId: device.id),
  );

  Future<void> _onDeviceDeleteRequested(Device device) => _confirmAndRun(
    device,
    title: 'Delete Device',
    message:
        'Delete ${device.name} and all of its data?\n\n'
        ' This cannot be undone.',
    verb: 'delete',
    progress: 'Deleting',
    done: 'deleted',
    action: (service) => service.deleteSimulator(deviceId: device.id),
  );

  /// Asks before a destructive [action] on a shut-down emulator / simulator.
  Future<void> _confirmAndRun(
    Device device, {
    required String title,
    required String message,
    required String verb,
    required String progress,
    required String done,
    required Future<bool> Function(DeviceService service) action,
  }) async {
    if (device.type.isPhysical) return;
    if (device.isRunning) {
      setState(
        () =>
            _statusMessage = 'Shut down ${device.name} before you $verb it (t)',
      );
      return;
    }

    final confirmed = await showConfirmDialog(
      context: context,
      title: title,
      message: message,
    );
    if (!mounted) return;
    if (!confirmed) {
      setState(() => _statusMessage = _buildIdleStatusMessage());
      return;
    }

    setState(() => _statusMessage = '$progress ${device.name}…');
    final service = switch (device.os) {
      DeviceOs.android => _di.adbService,
      DeviceOs.ios => _di.simctlService,
      DeviceOs.harmony => _di.harmonyService,
    };
    final ok = await action(service);
    if (!mounted) return;
    setState(
      () => _statusMessage = ok
          ? '${device.name} $done!'
          : 'Failed to $verb ${device.name}',
    );
    await _refreshDevices(silent: true);
  }

  Future<void> _onDeviceLogcatRequested(Device device) async {
    await showLogcatDialog(
      context: context,
      device: device,
      adbPath: _di.adbService.adbPath,
    );
  }

  bool _handlePluginShortcut(String key) {
    final device = _currentSelectedDevice;
    final commandRef = _plugins.commandByShortcut(key, device);
    if (commandRef != null) {
      _runPluginCommand(commandRef.plugin, commandRef.command, device);
      return true;
    }
    final plugin = _plugins.pluginByShortcut(key, device);
    if (plugin != null) {
      _openCommandMenuForPlugin(plugin, device);
      return true;
    }
    return false;
  }

  Future<void> _openSettingsFile() async {
    await _di.settingsService.openInEditor();
    if (!mounted) return;
    setState(
      () => _statusMessage =
          'Opened ${_di.settingsService.configFilePath} (changes apply on restart)',
    );
  }

  Future<void> _showPluginMenu() async {
    final device = _currentSelectedDevice;
    final plugins = _plugins.forDevice(device);
    if (plugins.isEmpty) {
      setState(() => _statusMessage = 'No plugins available for this device');
      return;
    }

    final plugin = await showPluginMenuDialog(
      context: context,
      plugins: plugins,
    );
    if (plugin == null) return;

    await _openCommandMenuForPlugin(plugin, device);
  }

  Future<void> _openCommandMenuForPlugin(
    PluginConfig plugin,
    Device? device,
  ) async {
    final commands = plugin.commandsFor(device);
    if (commands.isEmpty) {
      setState(
        () => _statusMessage = 'No commands available for ${plugin.label}',
      );
      return;
    }

    final command = await showCommandMenuDialog(
      context: context,
      title: plugin.label,
      commands: commands,
    );
    if (command == null) return;

    await _runPluginCommand(plugin, command, device);
  }

  Future<void> _runPluginCommand(
    PluginConfig plugin,
    PluginCommandConfig command,
    Device? device,
  ) async {
    setState(() => _statusMessage = 'Checking ${command.label}…');
    final available = await _di.pluginRunner.isAvailable(plugin, command);
    if (!available) {
      setState(
        () => _statusMessage =
            '${command.command} not found. Please install it first.',
      );
      return;
    }

    setState(() => _statusMessage = 'Launching ${command.label}…');
    final result = await _di.pluginRunner.run(command, device);
    setState(() => _statusMessage = result.message);
  }

  @override
  Component build(BuildContext context) {
    return TuiTheme(data: _themeData, child: _buildShell(context));
  }

  Component _buildShell(BuildContext context) {
    return Focusable(
      focused: true,
      onKeyEvent: _handleGlobalKey,
      child: Column(
        children: [
          AppHeader(themeName: _settings.themeName, update: _update),
          Expanded(
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      if (_androidDevices.isNotEmpty)
                        Expanded(child: _androidDevicesPanel()),
                      Expanded(flex: 2, child: _androidEmulatorsPanel()),
                      if (_iosDevices.isNotEmpty)
                        Expanded(child: _iosDevicePanel()),
                      Expanded(flex: 2, child: _iosSimulatorsPanel()),
                    ],
                  ),
                ),
                Expanded(
                  flex: 2,
                  child: DeviceDetailPanel(device: _currentSelectedDevice),
                ),
              ],
            ),
          ),
          AppStatusBar(message: _statusMessage),
        ],
      ),
    );
  }

  Component _androidDevicesPanel() {
    final focused = _focusKey == 'android';
    final st = context.simutilTheme;
    return Container(
      decoration: focused
          ? st.focusedPanel('Android Devices')
          : st.unfocusedPanel('Android Devices'),
      child: DeviceListComponent(
        devices: _androidDevices,
        focused: focused,
        isLoading: _loadingAndroidDevices,
        selectedIndex: _androidDeviceSelectedIndex,
        emptyMessage: 'No Android devices found',
        onSelectionChanged: (i) => setState(() {
          _androidDeviceSelectedIndex = i;
        }),
        onDeviceLaunchRequested: null,
        onDeviceShowOptions: null,
        onDeviceLogcatRequested: _onDeviceLogcatRequested,
      ),
    );
  }

  Component _androidEmulatorsPanel() {
    final focused = _focusKey == 'android-emulators';
    final st = context.simutilTheme;
    return Container(
      decoration: focused
          ? st.focusedPanel('Android Emulators')
          : st.unfocusedPanel('Android Emulators'),
      child: DeviceListComponent(
        devices: _androidEmulators,
        focused: focused,
        isLoading: _loadingAndroidEmulators,
        selectedIndex: _androidEmulatorSelectedIndex,
        onDeviceShutdownRequested: _onDeviceShutdownRequested,
        onDeviceWipeRequested: _onDeviceWipeRequested,
        onDeviceDeleteRequested: _onDeviceDeleteRequested,
        emptyMessage: 'No Android emulators found',
        onSelectionChanged: (i) => setState(() {
          _androidEmulatorSelectedIndex = i;
          _statusMessage = _buildIdleStatusMessage();
        }),
        onDeviceLaunchRequested: _onDeviceDefaultLaunch,
        onDeviceShowOptions: _onDeviceShowOptions,
        onDeviceLogcatRequested: _onDeviceLogcatRequested,
      ),
    );
  }

  Component _iosSimulatorsPanel() {
    final st = context.simutilTheme;
    final focused = _focusKey == 'ios-simulators';
    final isSupported = Platform.isMacOS;
    if (!isSupported) {
      return Container(
        decoration: focused
            ? st.focusedPanel('iOS Simulators')
            : st.unfocusedPanel('iOS Simulators'),
        child: Center(
          child: Text(
            'iOS simulators are only supported on macOS',
            style: st.dimmed,
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    return Container(
      decoration: focused
          ? st.focusedPanel('iOS Simulators')
          : st.unfocusedPanel('iOS Simulators'),
      child: DeviceListComponent(
        devices: _iosSimulators,
        focused: focused,
        isLoading: _loadingIosSimulators,
        selectedIndex: _iosSimulatorSelectedIndex,
        loadingMessage: 'Loading devices...\nFirst load may take a while',
        emptyMessage: 'No iOS simulators found',
        onSelectionChanged: (i) => setState(() {
          _iosSimulatorSelectedIndex = i;
          _statusMessage = _buildIdleStatusMessage();
        }),
        onDeviceLaunchRequested: _onDeviceDefaultLaunch,
        onDeviceShowOptions: _onDeviceShowOptions,
        onDeviceShutdownRequested: _onDeviceShutdownRequested,
        onDeviceWipeRequested: _onDeviceWipeRequested,
        onDeviceDeleteRequested: _onDeviceDeleteRequested,
      ),
    );
  }

  Component _iosDevicePanel() {
    final st = context.simutilTheme;
    final focused = _focusKey == 'ios';
    return Container(
      decoration: focused
          ? st.focusedPanel('iOS Devices')
          : st.unfocusedPanel('iOS Devices'),
      child: DeviceListComponent(
        devices: _iosDevices,
        focused: focused,
        isLoading: _loadingIosDevices,
        selectedIndex: _iosDeviceSelectedInded,
        emptyMessage: 'No iOS devices found',
        onSelectionChanged: (i) => setState(() => _iosDeviceSelectedInded = i),
        onDeviceLaunchRequested: _onDeviceDefaultLaunch,
        onDeviceShowOptions: _onDeviceShowOptions,
      ),
    );
  }
}
