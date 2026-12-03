import 'dart:async';
import 'dart:io';

import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_harmony/src/harmony_output.dart';
import 'package:simutil_harmony/src/models/harmony_emulator_instance.dart';

/// Starts the long-lived emulator manager for
/// `HarmonyDeviceService.launchDevice`; `Process.start` by default.
///
/// The Emulator CLI stays attached for as long as the emulator runs, so it
/// cannot go through [CommandExec] (which waits for exit and kills on
/// timeout). This mirrors the Android emulator launcher.
typedef HarmonyEmulatorProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      ProcessStartMode mode,
    });

/// HarmonyOS hardware devices and emulators through `hdc`, plus the DevEco
/// Studio Emulator CLI for emulator lifecycle.
///
/// `hdc` handles connected devices and running emulators (list, install,
/// shell, logs, files, screenshots, input, port forwarding). The Emulator CLI
/// handles instances that are not running (create, start, stop, delete) and
/// windowless input on a running emulator instance.
abstract interface class HarmonyDeviceService implements DeviceService {
  /// Runs both tools through [exec], resolving their paths from
  /// `SIMUTIL_HDC_PATH` / `SIMUTIL_HARMONY_EMULATOR`, common install
  /// locations, then `PATH`. Overrides and [fileExists] are test seams.
  factory HarmonyDeviceService(
    CommandExec exec, {
    String? hdcPathOverride,
    String? emulatorPathOverride,
    Map<String, String>? environment,
    bool Function(String path)? fileExists,
    bool? isMacOS,
    String? screenshotDirectoryOverride,
    HarmonyEmulatorProcessStarter? startProcess,
    Duration? launchGracePeriod,
  }) = _HarmonyDeviceService;

  /// Resolved `hdc` executable.
  String get hdcPath;

  /// Resolved DevEco Emulator executable.
  String get emulatorPath;

  /// Whether the Emulator CLI is installed on this host.
  bool get emulatorAvailable;

  /// Emulator instances from `Emulator -list -details`.
  Future<List<HarmonyEmulatorInstance>> listEmulatorInstances();

  /// Creates an emulator instance. Throws [ArgumentError] for invalid names
  /// (letters, digits, spaces, `_` and `+` only — no hyphens), and
  /// [StateError] when the Emulator CLI refuses.
  Future<void> createSimulator({
    required String name,
    required String deviceType,
    required String osVersion,
    String? instancePath,
    String? imageRoot,
    String? screenProfile,
  });

  /// Connected `hdc` targets, including running emulators.
  Future<List<HdcTarget>> listTargets();

  /// Resolves the `hdc` connection key for [deviceId], which may be an
  /// emulator instance name (returning its connected local target) rather
  /// than an hdc serial.
  Future<String> hdcKeyFor(String deviceId);

  /// Installs the `.hap` / `.hsp` at [path] on [deviceId].
  Future<void> install({required String deviceId, required String path});

  /// Uninstalls bundle [bundleName] from [deviceId].
  Future<void> uninstall({
    required String deviceId,
    required String bundleName,
  });

  /// Runs [command] in the device shell and returns its output.
  Future<CommandResult> shell(String deviceId, List<String> command);

  /// Recent `hilog` lines; `hilog -x` returns what is buffered and exits.
  Future<String> logs(String deviceId, {int lines = 200});

  /// Copies [local] to [remote] on the device.
  Future<void> sendFile({
    required String deviceId,
    required String local,
    required String remote,
  });

  /// Copies [remote] on the device to [local].
  Future<void> receiveFile({
    required String deviceId,
    required String remote,
    required String local,
  });

  /// PNG/JPEG bytes of the current screen.
  ///
  /// Physical devices and running emulators use
  /// `snapshot_display -f <tmp>` + `file recv`; an emulator instance falls
  /// back to `Emulator -instance <name> -screenshot`.
  Future<List<int>> screenshot(String deviceId);

  /// Screen size in pixels, from the emulator config or the layout root.
  Future<(int, int)> screenSize(String deviceId);

  /// Visible elements of the accessibility tree (`uitest dumpLayout`).
  Future<List<UiElement>> elements(String deviceId);

  /// Taps pixel ([x], [y]).
  Future<void> tap(String deviceId, int x, int y);

  /// Taps the widget with [widgetId] (emulator CLI) or the element whose id
  /// matches it (physical devices).
  Future<void> tapWidget(String deviceId, String widgetId);

  /// Swipes from ([fromX], [fromY]) to ([toX], [toY]).
  Future<void> swipe(
    String deviceId, {
    required int fromX,
    required int fromY,
    required int toX,
    required int toY,
  });

  /// Sends a key such as `Back`, `Home`, `Power`, `VolumeUp` or a key code.
  Future<void> keyEvent(String deviceId, String key);

  /// Types [text] at the current focus.
  Future<void> inputText(String deviceId, String text);

  /// `hdc fport tcp:<localPort> <remoteNode>`.
  Future<bool> forwardPort({
    String? deviceId,
    required int localPort,
    required String remoteNode,
  });

  /// `hdc rport <remoteNode> tcp:<localPort>`.
  Future<bool> reversePort({
    String? deviceId,
    required int localPort,
    required String remoteNode,
  });

  /// `hdc tconn <host>`; returns the tool's message so callers can show it.
  Future<({bool success, String message})> connect(String host);

  /// `hdc tconn <host> -remove`.
  Future<bool> disconnect(String host);
}

/// Files that hold an emulator instance's mutable state; wiping them is the
/// DevEco equivalent of a factory reset.
const harmonyWipedFiles = [
  'userdata.img',
  'userdata.img.qcow2',
  'cache.img',
  'cache.img.qcow2',
  'snapshots',
];

/// Instance names accept letters, digits, spaces, `_` and `+`; a hyphen
/// makes `Emulator -create` fail, so reject it up front with a reason.
final harmonyInstanceNamePattern = RegExp(r'^[A-Za-z0-9 _+]+$');

class _HarmonyDeviceService implements HarmonyDeviceService {
  _HarmonyDeviceService(
    this._exec, {
    String? hdcPathOverride,
    String? emulatorPathOverride,
    Map<String, String>? environment,
    bool Function(String path)? fileExists,
    bool? isMacOS,
    String? screenshotDirectoryOverride,
    HarmonyEmulatorProcessStarter? startProcess,
    Duration? launchGracePeriod,
  }) : _hdcOverride = hdcPathOverride,
       _emulatorOverride = emulatorPathOverride,
       _environment = environment,
       _fileExists = fileExists,
       _isMacOS = isMacOS ?? Platform.isMacOS,
       _screenshotDirectoryOverride = screenshotDirectoryOverride,
       _startProcess = startProcess ?? Process.start,
       _launchGracePeriod = launchGracePeriod ?? const Duration(seconds: 5);

  static const _listTimeout = Duration(seconds: 20);
  static const _installTimeout = Duration(minutes: 5);
  static const _watchInterval = Duration(seconds: 3);
  static const _defaultEmulatorPath =
      '/Applications/DevEco-Studio.app/Contents/tools/emulator/Emulator';

  final CommandExec _exec;
  final String? _hdcOverride;
  final String? _emulatorOverride;
  final Map<String, String>? _environment;
  final bool Function(String path)? _fileExists;
  final bool _isMacOS;
  final String? _screenshotDirectoryOverride;
  final HarmonyEmulatorProcessStarter _startProcess;
  final Duration _launchGracePeriod;

  final _screenSizes = <String, (int, int)>{};

  Map<String, String> get _env => _environment ?? Platform.environment;

  bool _pathExists(String path) =>
      _fileExists?.call(path) ?? File(path).existsSync();

  @override
  String get hdcPath {
    final override = _hdcOverride ?? _env['SIMUTIL_HDC_PATH'];
    if (override != null && override.isNotEmpty) return override;
    final home = _env['HOME'] ?? '';
    final candidates = [
      if (home.isNotEmpty) '$home/.local/bin/hdc',
      '/opt/homebrew/bin/hdc',
      '/usr/local/bin/hdc',
    ];
    for (final path in candidates) {
      if (_pathExists(path)) return path;
    }
    return 'hdc';
  }

  @override
  String get emulatorPath {
    final override = _emulatorOverride ?? _env['SIMUTIL_HARMONY_EMULATOR'];
    if (override != null && override.isNotEmpty) return override;
    return _defaultEmulatorPath;
  }

  @override
  bool get emulatorAvailable => _pathExists(emulatorPath);

  void _requireEmulator() {
    if (!_isMacOS &&
        _emulatorOverride == null &&
        _env['SIMUTIL_HARMONY_EMULATOR'] == null) {
      throw UnsupportedError(
        'The HarmonyOS emulator lifecycle needs macOS and DevEco Studio. '
        'hdc still works for physical devices and emulators started '
        'elsewhere; set SIMUTIL_HARMONY_EMULATOR to override.',
      );
    }
    if (!emulatorAvailable) {
      throw StateError(
        'DevEco Emulator not found at "$emulatorPath". Install DevEco '
        'Studio or set SIMUTIL_HARMONY_EMULATOR to its Emulator binary.',
      );
    }
  }

  Future<CommandResult> _run(
    String command,
    List<String> arguments, {
    Duration? timeout,
    CommandPriority priority = CommandPriority.normal,
    bool swallowErrors = false,
  }) async {
    try {
      return await _exec.run(
        command,
        arguments: arguments,
        timeout: timeout,
        priority: priority,
      );
    } on TimeoutException {
      if (swallowErrors) {
        return const CommandResult(
          stdout: '',
          stderr: 'Command timed out',
          exitCode: 1,
        );
      }
      rethrow;
    } on ProcessException catch (e) {
      if (swallowErrors) {
        return CommandResult(stdout: '', stderr: e.message, exitCode: 1);
      }
      rethrow;
    }
  }

  Future<CommandResult> _emulator(
    List<String> arguments, {
    Duration? timeout,
    CommandPriority priority = CommandPriority.normal,
    bool swallowErrors = false,
  }) {
    _requireEmulator();
    return _run(
      emulatorPath,
      arguments,
      timeout: timeout,
      priority: priority,
      swallowErrors: swallowErrors,
    );
  }

  Future<CommandResult> _hdc(
    List<String> arguments, {
    String? deviceId,
    Duration? timeout,
    CommandPriority priority = CommandPriority.normal,
    bool swallowErrors = false,
  }) => _run(
    hdcPath,
    [
      if (deviceId != null) ...['-t', deviceId],
      ...arguments,
    ],
    timeout: timeout,
    priority: priority,
    swallowErrors: swallowErrors,
  );

  String _combined(CommandResult result) =>
      '${result.stdout}${result.stderr}'.trim();

  static bool _succeeded(CommandResult result) =>
      result.success &&
      !RegExp(
        r'\[Fail\]|^error:',
        caseSensitive: false,
      ).hasMatch('${result.stdout}${result.stderr}'.trimLeft());

  @override
  Future<bool> isAvailable() async {
    try {
      final result = await _hdc(
        ['version'],
        timeout: const Duration(seconds: 10),
        priority: CommandPriority.background,
      );
      return result.success;
    } catch (_) {
      return false;
    }
  }

  @override
  Stream<void> watchDevices() {
    late StreamController<void> controller;
    Timer? timer;
    String? last;
    Future<void> poll() async {
      final result = await _hdc(
        ['list', 'targets', '-v'],
        timeout: const Duration(seconds: 10),
        priority: CommandPriority.background,
        swallowErrors: true,
      );
      if (!result.success || controller.isClosed) return;
      final next = result.stdout;
      if (last != null && last != next) controller.add(null);
      last = next;
    }

    controller = StreamController<void>.broadcast(
      onListen: () {
        unawaited(poll());
        timer = Timer.periodic(_watchInterval, (_) => unawaited(poll()));
      },
      onCancel: () {
        timer?.cancel();
        timer = null;
      },
    );
    return controller.stream;
  }

  @override
  Future<List<Device>> getSimulators() async {
    if (!emulatorAvailable) return [];
    try {
      final result = await _emulator(
        ['-list', '-details'],
        timeout: _listTimeout,
        priority: CommandPriority.background,
        swallowErrors: true,
      );
      if (!result.success) return [];
      final targets = await listTargets();
      final localConnected = targets.any(
        (t) => t.isLocalEmulator && t.connected,
      );
      return [
        for (final instance in HarmonyEmulatorInstance.parseList(result.stdout))
          instance.toDevice(
            state: !instance.isRunning
                ? DeviceState.shutdown
                : localConnected
                ? DeviceState.booted
                : DeviceState.booting,
          ),
      ];
    } catch (_) {
      return [];
    }
  }

  @override
  Future<List<Device>> getPhysicalDevices() async {
    try {
      final targets = await listTargets();
      final devices = [
        for (final target in targets)
          if (!target.isLocalEmulator) _physicalDevice(target),
      ];
      return await Future.wait(devices);
    } catch (_) {
      return [];
    }
  }

  Future<Device> _physicalDevice(HdcTarget target) async {
    final name = await _parameter(target.id, 'const.product.name');
    final api = await _parameter(target.id, 'const.ohos.apiversion');
    return Device.harmony(
      id: target.id,
      name: name.isNotEmpty ? name : target.id,
      platform: api.isNotEmpty ? 'HarmonyOS API $api' : 'HarmonyOS',
      type: DeviceType.physical,
      state: target.connected ? DeviceState.booted : DeviceState.booting,
    );
  }

  Future<String> _parameter(String deviceId, String name) async {
    final result = await _hdc(
      ['shell', 'param', 'get', name],
      deviceId: deviceId,
      timeout: const Duration(seconds: 10),
      priority: CommandPriority.background,
      swallowErrors: true,
    );
    return result.success ? result.stdout.trim() : '';
  }

  @override
  Future<List<HdcTarget>> listTargets() async {
    final result = await _hdc(
      ['list', 'targets', '-v'],
      timeout: _listTimeout,
      priority: CommandPriority.background,
      swallowErrors: true,
    );
    return result.success ? HdcTarget.parse(result.stdout) : const [];
  }

  @override
  Future<List<HarmonyEmulatorInstance>> listEmulatorInstances() async {
    if (!emulatorAvailable) return const [];
    final result = await _emulator(
      ['-list', '-details'],
      timeout: _listTimeout,
      priority: CommandPriority.background,
      swallowErrors: true,
    );
    return result.success
        ? HarmonyEmulatorInstance.parseList(result.stdout)
        : const [];
  }

  @override
  Future<void> createSimulator({
    required String name,
    required String deviceType,
    required String osVersion,
    String? instancePath,
    String? imageRoot,
    String? screenProfile,
  }) async {
    if (!harmonyInstanceNamePattern.hasMatch(name)) {
      throw ArgumentError.value(
        name,
        'name',
        'HarmonyOS emulator names may contain only letters, digits, spaces, '
            '"_" and "+" (hyphens are not allowed)',
      );
    }
    final result = await _emulator([
      '-create',
      name,
      '-deviceType',
      deviceType,
      '-osVersion',
      osVersion,
      if (instancePath != null) ...['-instancePath', instancePath],
      if (imageRoot != null) ...['-imageRoot', imageRoot],
      if (screenProfile != null) ...['-screenProfile', screenProfile],
    ], timeout: const Duration(minutes: 2));
    if (!_succeeded(result)) {
      throw StateError(
        'Could not create emulator "$name": ${_failureMessage(result)}',
      );
    }
  }

  @override
  Future<void> launchDevice({
    required String deviceId,
    List<String> additionalArgs = const [],
    bool headless = false,
  }) async {
    _requireEmulator();
    final Process process;
    try {
      process = await _startProcess(emulatorPath, [
        '-start',
        deviceId,
        if (headless) '-noWindow',
        // Publishes screen frames in the shared-memory segment the stream
        // session reads; without it the emulator has no video output.
        '-streamOutput',
        ...additionalArgs,
      ], mode: ProcessStartMode.detachedWithStdio);
    } on ProcessException catch (e) {
      throw DeviceLaunchException(
        deviceId,
        'Could not start ${e.executable}: ${e.message}',
      );
    }
    unawaited(process.stdin.close().catchError((_) {}));

    // The manager stays attached while the emulator runs. Both pipes closing
    // within the grace period means it exited instead (bad licence, unknown
    // instance, image problem), so surface its output.
    final output = StringBuffer();
    final closed = [Completer<void>(), Completer<void>()];
    final subscriptions = [
      for (final (i, stream) in [process.stdout, process.stderr].indexed)
        stream
            .transform(systemEncoding.decoder)
            .listen(
              output.write,
              onError: (Object _) {},
              onDone: closed[i].complete,
              cancelOnError: false,
            ),
    ];
    final exited = await Future.wait([
      for (final c in closed) c.future,
    ]).then((_) => true).timeout(_launchGracePeriod, onTimeout: () => false);
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    if (exited) {
      final text = output.toString();
      final license = licenseHint(text, emulatorPath);
      throw DeviceLaunchException(
        deviceId,
        license ?? 'Could not start "$deviceId": ${_launchError(text)}',
      );
    }
  }

  /// The last few lines the emulator printed before exiting.
  static String _launchError(String output) {
    final lines = output
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty) return 'The emulator exited right after starting';
    return lines.skip(lines.length > 5 ? lines.length - 5 : 0).join('\n');
  }

  /// The actionable error for an unaccepted HarmonyOS emulator licence, or
  /// null when [output] does not mention one.
  static String? licenseHint(String output, String emulatorPath) {
    if (!RegExp(
      r'license|licence|agreement',
      caseSensitive: false,
    ).hasMatch(output)) {
      return null;
    }
    return 'The HarmonyOS emulator licence has not been accepted. Accept it '
        'once, then retry:\n  "$emulatorPath" -license accept';
  }

  @override
  Future<bool> shutdownSimulator({required String deviceId}) async {
    try {
      final result = await _emulator(
        ['-stop', deviceId],
        timeout: const Duration(minutes: 1),
        priority: CommandPriority.interactive,
        swallowErrors: true,
      );
      return _succeeded(result);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> deleteSimulator({required String deviceId}) async {
    try {
      final result = await _emulator(
        ['-delete', deviceId, '-force'],
        timeout: const Duration(minutes: 1),
        priority: CommandPriority.interactive,
        swallowErrors: true,
      );
      return _succeeded(result);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<bool> wipeData({required String deviceId}) async {
    try {
      final instance = await _findInstance(deviceId);
      if (instance == null || instance.isRunning) return false;
      for (final name in harmonyWipedFiles) {
        final path = '${instance.instancePath}/$name';
        switch (FileSystemEntity.typeSync(path)) {
          case FileSystemEntityType.directory:
            await Directory(path).delete(recursive: true);
          case FileSystemEntityType.file:
            await File(path).delete();
          default:
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<HarmonyEmulatorInstance?> _findInstance(String name) async {
    final instances = await listEmulatorInstances();
    for (final instance in instances) {
      if (instance.name == name) return instance;
    }
    return null;
  }

  String _failureMessage(CommandResult result) {
    final output = _combined(result);
    if (output.isEmpty) {
      return 'the tool exited with code ${result.exitCode}';
    }
    final lines = output.split('\n').where((l) => l.trim().isNotEmpty).toList();
    return lines.skip(lines.length > 4 ? lines.length - 4 : 0).join('\n');
  }

  /// Resolves the hdc connection key for [deviceId], which may be an
  /// emulator instance name rather than an hdc serial.
  @override
  Future<String> hdcKeyFor(String deviceId) async {
    final targets = await listTargets();
    if (targets.any((t) => t.id == deviceId)) return deviceId;
    final instances = await listEmulatorInstances();
    if (instances.any((i) => i.name == deviceId)) {
      final local = targets
          .where((t) => t.isLocalEmulator && t.connected)
          .firstOrNull;
      if (local != null) return local.id;
      throw StateError(
        '"$deviceId" is not connected to hdc yet; wait for it to finish '
        'booting.',
      );
    }
    return deviceId;
  }

  Future<bool> _isEmulatorInstance(String deviceId) async {
    if (!emulatorAvailable) return false;
    if (deviceId.contains(':')) return false;
    return (await listEmulatorInstances()).any((i) => i.name == deviceId);
  }

  @override
  Future<void> install({required String deviceId, required String path}) async {
    final key = await hdcKeyFor(deviceId);
    final result = await _hdc(
      ['install', '-r', path],
      deviceId: key,
      timeout: _installTimeout,
      priority: CommandPriority.interactive,
    );
    final output = _combined(result);
    if (!_succeeded(result) ||
        !RegExp('successfully', caseSensitive: false).hasMatch(output)) {
      throw StateError('Could not install $path on $deviceId: $output');
    }
  }

  @override
  Future<void> uninstall({
    required String deviceId,
    required String bundleName,
  }) async {
    final key = await hdcKeyFor(deviceId);
    final result = await _hdc(
      ['uninstall', '-n', bundleName],
      deviceId: key,
      timeout: const Duration(minutes: 1),
      priority: CommandPriority.interactive,
    );
    final output = _combined(result);
    if (!_succeeded(result) ||
        !RegExp('successfully', caseSensitive: false).hasMatch(output)) {
      throw StateError(
        'Could not uninstall $bundleName from $deviceId: $output',
      );
    }
  }

  @override
  Future<CommandResult> shell(String deviceId, List<String> command) async {
    final key = await hdcKeyFor(deviceId);
    return _hdc(
      ['shell', ...command],
      deviceId: key,
      timeout: const Duration(seconds: 30),
    );
  }

  @override
  Future<String> logs(String deviceId, {int lines = 200}) async {
    final key = await hdcKeyFor(deviceId);
    final result = await _hdc(
      ['hilog', '-x', '-z', '$lines'],
      deviceId: key,
      timeout: const Duration(seconds: 30),
      priority: CommandPriority.background,
    );
    return _combined(result);
  }

  @override
  Future<void> sendFile({
    required String deviceId,
    required String local,
    required String remote,
  }) async {
    final key = await hdcKeyFor(deviceId);
    final result = await _hdc(
      ['file', 'send', local, remote],
      deviceId: key,
      timeout: _installTimeout,
    );
    if (!_succeeded(result)) {
      throw StateError('Could not send $local: ${_combined(result)}');
    }
  }

  @override
  Future<void> receiveFile({
    required String deviceId,
    required String remote,
    required String local,
  }) async {
    final key = await hdcKeyFor(deviceId);
    final result = await _hdc(
      ['file', 'recv', remote, local],
      deviceId: key,
      timeout: _installTimeout,
    );
    if (!_succeeded(result)) {
      throw StateError('Could not receive $remote: ${_combined(result)}');
    }
  }

  @override
  Future<List<int>> screenshot(String deviceId) async {
    if (await _isEmulatorInstance(deviceId)) {
      return _emulatorScreenshot(deviceId);
    }
    return _hdcScreenshot(deviceId);
  }

  Future<List<int>> _hdcScreenshot(String deviceId) async {
    final key = await hdcKeyFor(deviceId);
    final remote =
        '/data/local/tmp/simutil-shot-'
        '${DateTime.now().microsecondsSinceEpoch}.png';
    final temp = await Directory.systemTemp.createTemp('simutil_harmony_shot');
    try {
      var result = await _hdc(
        ['shell', 'snapshot_display', '-t', 'png', '-f', remote],
        deviceId: key,
        timeout: const Duration(seconds: 20),
      );
      if (!_succeeded(result)) {
        // Older builds expose uitest screenCap instead.
        result = await _hdc(
          ['shell', 'uitest', 'screenCap', '-p', remote],
          deviceId: key,
          timeout: const Duration(seconds: 20),
        );
      }
      if (!_succeeded(result)) {
        throw StateError(
          'Screenshot failed on $deviceId: ${_combined(result)}',
        );
      }
      final local = '${temp.path}/shot.png';
      final received = await _hdc(
        ['file', 'recv', remote, local],
        deviceId: key,
        timeout: const Duration(seconds: 30),
      );
      if (!_succeeded(received)) {
        throw StateError(
          'Could not copy the screenshot from $deviceId: '
          '${_combined(received)}',
        );
      }
      unawaited(
        _hdc(
          ['shell', 'rm', '-f', remote],
          deviceId: key,
          timeout: const Duration(seconds: 10),
          swallowErrors: true,
        ),
      );
      return await File(local).readAsBytes();
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<List<int>> _emulatorScreenshot(String deviceId) async {
    final temp = await Directory.systemTemp.createTemp('simutil_harmony_shot');
    try {
      final target = '${temp.path}/shot.png';
      final started = DateTime.now().subtract(const Duration(seconds: 1));
      final result = await _emulator(
        ['-instance', deviceId, '-screenshot', '-screenshotPath', target],
        timeout: const Duration(seconds: 30),
        swallowErrors: true,
      );
      if (File(target).existsSync()) return await File(target).readAsBytes();
      // HarmonyOS Emulator 26.0.1 ignores -screenshotPath and writes to
      // ~/Pictures/Screenshot_<timestamp>.png; pick the newest file.
      final directory = screenshotDirectory;
      if (directory != null && directory.existsSync()) {
        final shots =
            directory
                .listSync()
                .whereType<File>()
                .where((f) => f.path.toLowerCase().endsWith('.png'))
                .where((f) => f.statSync().modified.isAfter(started))
                .toList()
              ..sort(
                (a, b) =>
                    b.statSync().modified.compareTo(a.statSync().modified),
              );
        if (shots.isNotEmpty) return await shots.first.readAsBytes();
      }
      throw StateError(
        'The emulator did not write a screenshot (exit '
        '${result.exitCode}). ${_failureMessage(result)}',
      );
    } finally {
      await temp.delete(recursive: true);
    }
  }

  /// Where the Emulator CLI drops screenshots when it ignores
  /// `-screenshotPath`; `~/Pictures` by default.
  Directory? get screenshotDirectory {
    if (_screenshotDirectoryOverride case final path?) return Directory(path);
    final home = _env['HOME'] ?? Platform.environment['HOME'];
    if (home == null || home.isEmpty) return null;
    return Directory('$home/Pictures');
  }

  @override
  Future<(int, int)> screenSize(String deviceId) async {
    if (_screenSizes[deviceId] case final size?) return size;
    if (await _isEmulatorInstance(deviceId)) {
      final instance = await _findInstance(deviceId);
      final width = instance?.screenWidth;
      final height = instance?.screenHeight;
      if (width != null && height != null) {
        return _screenSizes[deviceId] = (width, height);
      }
    }
    final layout = await _layout(deviceId);
    return _screenSizes[deviceId] = (layout.width, layout.height);
  }

  @override
  Future<List<UiElement>> elements(String deviceId) async =>
      (await _layout(deviceId)).elements;

  Future<HarmonyLayout> _layout(String deviceId) async {
    final key = await hdcKeyFor(deviceId);
    final result = await _hdc(
      ['shell', 'uitest', 'dumpLayout'],
      deviceId: key,
      timeout: const Duration(seconds: 30),
    );
    if (!result.success) {
      throw StateError(
        'Could not read the layout of $deviceId: ${_combined(result)}',
      );
    }
    final output = result.stdout.trim();
    if (output.startsWith('{')) return parseHarmonyLayout(output);
    final match = RegExp(r'saved to:\s*(\S+)').firstMatch(output);
    if (match == null) {
      throw StateError('uitest dumpLayout returned: $output');
    }
    final remote = match[1]!;
    final temp = await Directory.systemTemp.createTemp('simutil_harmony_ui');
    try {
      final local = '${temp.path}/layout.json';
      final received = await _hdc(
        ['file', 'recv', remote, local],
        deviceId: key,
        timeout: const Duration(seconds: 30),
      );
      if (!_succeeded(received)) {
        throw StateError(
          'Could not copy the layout from $deviceId: ${_combined(received)}',
        );
      }
      unawaited(
        _hdc(
          ['shell', 'rm', '-f', remote],
          deviceId: key,
          timeout: const Duration(seconds: 10),
          swallowErrors: true,
        ),
      );
      return parseHarmonyLayout(await File(local).readAsString());
    } finally {
      await temp.delete(recursive: true);
    }
  }

  @override
  Future<void> tap(String deviceId, int x, int y) async {
    if (await _isEmulatorInstance(deviceId)) {
      await _emulatorCommand(deviceId, ['-click', '$x $y']);
      return;
    }
    await _uiInput(deviceId, ['click', '$x', '$y']);
  }

  @override
  Future<void> tapWidget(String deviceId, String widgetId) async {
    if (await _isEmulatorInstance(deviceId)) {
      await _emulatorCommand(deviceId, ['-click', widgetId]);
      return;
    }
    final element = findElement(await elements(deviceId), widgetId);
    if (element == null) {
      throw StateError('No widget with id or label "$widgetId" on $deviceId');
    }
    if (element.handle case (final int x, final int y)) {
      await tap(deviceId, x, y);
      return;
    }
    final (width, height) = await screenSize(deviceId);
    await tap(
      deviceId,
      (element.centerX * width).round(),
      (element.centerY * height).round(),
    );
  }

  @override
  Future<void> swipe(
    String deviceId, {
    required int fromX,
    required int fromY,
    required int toX,
    required int toY,
  }) async {
    if (await _isEmulatorInstance(deviceId)) {
      await _emulatorCommand(deviceId, ['-slide', '$fromX $fromY $toX $toY']);
      return;
    }
    await _uiInput(deviceId, ['swipe', '$fromX', '$fromY', '$toX', '$toY']);
  }

  @override
  Future<void> keyEvent(String deviceId, String key) async {
    if (await _isEmulatorInstance(deviceId)) {
      switch (key.toLowerCase()) {
        case 'power':
          await _emulatorCommand(deviceId, ['-power']);
          return;
        case 'volumeup' || 'volume_up':
          await _emulatorCommand(deviceId, ['-volume', 'up']);
          return;
        case 'volumedown' || 'volume_down':
          await _emulatorCommand(deviceId, ['-volume', 'down']);
          return;
      }
    }
    await _uiInput(deviceId, ['keyEvent', key]);
  }

  @override
  Future<void> inputText(String deviceId, String text) async {
    final key = await hdcKeyFor(deviceId);
    final result = await _hdc(
      ['shell', 'uitest', 'uiInput', 'text', text],
      deviceId: key,
      timeout: const Duration(seconds: 30),
    );
    if (!_succeeded(result)) {
      throw StateError('Typing failed on $deviceId: ${_combined(result)}');
    }
  }

  Future<void> _uiInput(String deviceId, List<String> input) async {
    final key = await hdcKeyFor(deviceId);
    final result = await _hdc(
      ['shell', 'uitest', 'uiInput', ...input],
      deviceId: key,
      timeout: const Duration(seconds: 30),
    );
    if (!_succeeded(result)) {
      throw StateError('Input failed on $deviceId: ${_combined(result)}');
    }
  }

  Future<void> _emulatorCommand(String deviceId, List<String> command) async {
    final result = await _emulator([
      '-instance',
      deviceId,
      ...command,
    ], timeout: const Duration(seconds: 30));
    if (!_succeeded(result)) {
      throw StateError(
        'Emulator command failed on $deviceId: ${_combined(result)}',
      );
    }
  }

  @override
  Future<bool> forwardPort({
    String? deviceId,
    required int localPort,
    required String remoteNode,
  }) async {
    final key = deviceId == null ? null : await hdcKeyFor(deviceId);
    final result = await _hdc([
      'fport',
      'tcp:$localPort',
      remoteNode,
    ], deviceId: key);
    return _succeeded(result);
  }

  @override
  Future<bool> reversePort({
    String? deviceId,
    required int localPort,
    required String remoteNode,
  }) async {
    final key = deviceId == null ? null : await hdcKeyFor(deviceId);
    final result = await _hdc([
      'rport',
      remoteNode,
      'tcp:$localPort',
    ], deviceId: key);
    return _succeeded(result);
  }

  @override
  Future<({bool success, String message})> connect(String host) async {
    final result = await _hdc(
      ['tconn', host],
      timeout: const Duration(seconds: 20),
      priority: CommandPriority.interactive,
      swallowErrors: true,
    );
    final output = _combined(result);
    final success =
        _succeeded(result) &&
        !RegExp(r'fail|error', caseSensitive: false).hasMatch(output);
    return (
      success: success,
      message: output.isEmpty
          ? (success ? 'Connected to $host' : 'Failed')
          : output,
    );
  }

  @override
  Future<bool> disconnect(String host) async {
    final result = await _hdc(
      ['tconn', host, '-remove'],
      timeout: const Duration(seconds: 20),
      priority: CommandPriority.interactive,
      swallowErrors: true,
    );
    return _succeeded(result);
  }
}
