import 'dart:async';
import 'dart:developer';
import 'dart:io';

import 'package:simutil_adb/src/adb_device_watch.dart';
import 'package:simutil_adb/src/models/adb_connect_result.dart';
import 'package:simutil_adb/src/models/emulator_launch_exception.dart';
import 'package:simutil_adb/src/models/wireless_pairing_info.dart';
import 'package:simutil_core/simutil_core.dart';

/// Starts the emulator process for `AndroidDeviceService.launchDevice`;
/// `Process.start` by default.
typedef EmulatorProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      ProcessStartMode mode,
    });

/// Android emulators and hardware devices via `adb` and the SDK emulator.
class AndroidDeviceService implements DeviceService {
  /// Creates a service using [CommandExec] for all shell work.
  ///
  /// [androidHomeOverride] wins over `ANDROID_HOME` / `ANDROID_SDK_ROOT`.
  /// [environment], [fileExists], [isWindows], [isMacOS], [startProcess]
  /// and [launchGracePeriod] are test seams.
  AndroidDeviceService(
    this._exec, {
    String? androidHomeOverride,
    Map<String, String>? environment,
    bool Function(String path)? fileExists,
    bool? isWindows,
    bool? isMacOS,
    EmulatorProcessStarter? startProcess,
    Duration launchGracePeriod = const Duration(seconds: 5),
  }) : _androidHomeOverride = androidHomeOverride,
       _environment = environment,
       _fileExists = fileExists,
       _isWindows = isWindows ?? Platform.isWindows,
       _isMacOS = isMacOS ?? Platform.isMacOS,
       _startProcess = startProcess ?? Process.start,
       _launchGracePeriod = launchGracePeriod;

  static const Duration _deviceListTimeout = Duration(seconds: 15);
  static const Duration _wirelessTimeout = Duration(seconds: 15);
  static const Duration _pairTimeout = Duration(seconds: 30);
  static final RegExp _physicalDeviceIdPattern = RegExp(r'^[A-Za-z0-9._:-]+$');

  final CommandExec _exec;
  final String? _androidHomeOverride;
  final Map<String, String>? _environment;
  final bool Function(String path)? _fileExists;
  final bool _isWindows;
  final bool _isMacOS;
  final EmulatorProcessStarter _startProcess;
  final Duration _launchGracePeriod;

  /// SDK binaries are `adb.exe` / `emulator.exe` on Windows.
  String get _exe => _isWindows ? '.exe' : '';

  Map<String, String> get _env => _environment ?? Platform.environment;

  bool _pathExists(String path) =>
      _fileExists?.call(path) ?? File(path).existsSync();

  /// [_pathExists] for directories: `File.existsSync` is false for them.
  bool _dirExists(String path) =>
      _fileExists?.call(path) ?? Directory(path).existsSync();

  bool get _hasAdb => adbPath == 'adb' || _pathExists(adbPath);

  bool get _hasSdkEmulator => _pathExists(emulatorPath);

  /// Resolved Android SDK root: the override, `ANDROID_HOME` /
  /// `ANDROID_SDK_ROOT`, then the Android Studio default. On macOS a
  /// Homebrew `android-commandlinetools` SDK is used when the default is
  /// missing, since apps opened from Finder do not see the shell's
  /// `ANDROID_HOME`.
  String getAndroidHome() {
    final override = _androidHomeOverride;
    if (override != null && override.isNotEmpty) return override;

    final env = _env['ANDROID_HOME'] ?? _env['ANDROID_SDK_ROOT'];
    if (env != null && env.isNotEmpty) return env;

    if (_isWindows) return '${_env['LOCALAPPDATA'] ?? ''}/Android/Sdk';

    final home = _env['HOME'] ?? '';
    if (Platform.isLinux) return '$home/Android/Sdk';
    final studioSdk = '$home/Library/Android/sdk';
    if (!_isMacOS || _dirExists(studioSdk)) return studioSdk;
    const brewSdks = [
      '/opt/homebrew/share/android-commandlinetools',
      '/usr/local/share/android-commandlinetools',
    ];
    return brewSdks.firstWhere(_dirExists, orElse: () => studioSdk);
  }

  /// Path to `adb`: SDK `platform-tools`, then Homebrew / winget installs,
  /// then `PATH`. GUI apps on macOS do not inherit the shell PATH, and a
  /// fresh winget install is missing from an already running PATH.
  String get adbPath {
    final localAppData = _env['LOCALAPPDATA'] ?? '';
    final candidates = [
      '${getAndroidHome()}/platform-tools/adb$_exe',
      if (!_isWindows) ...['/opt/homebrew/bin/adb', '/usr/local/bin/adb'],
      if (_isWindows && localAppData.isNotEmpty)
        '$localAppData/Microsoft/WinGet/Links/adb.exe',
    ];
    for (final path in candidates) {
      if (_pathExists(path)) return path;
    }
    return 'adb';
  }

  /// Path to the SDK `emulator` binary.
  String get emulatorPath => '${getAndroidHome()}/emulator/emulator$_exe';

  @override
  Stream<void> watchDevices() => _hasAdb
      ? watchAndroidDevices(adbPath: adbPath, avdHome: avdHome)
      : const Stream.empty();

  @override
  Future<bool> isAvailable() async {
    if (!_hasAdb || !_hasSdkEmulator) return false;
    try {
      final adbOk = await _exec.run(adbPath, arguments: ['version']);
      final emuOk = await _exec.run(emulatorPath, arguments: ['-list-avds']);
      return adbOk.success && emuOk.success;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<List<Device>> getSimulators() => _listEmulators();

  Future<List<Device>> _listEmulators() async {
    if (!_hasSdkEmulator) return [];

    try {
      final result = await _exec.run(
        emulatorPath,
        arguments: ['-list-avds'],
        priority: CommandPriority.background,
        timeout: _deviceListTimeout,
      );
      if (!result.success) throw _listFailure('emulator -list-avds', result);

      final avdNames = result.stdout
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .toList();

      final runningMap = await _getRunningAvdMap();

      return avdNames.map((name) {
        return Device(
          id: runningMap[name] ?? name,
          name: name,
          os: DeviceOs.android,
          type: DeviceType.simulator,
          platform: _avdPlatform(name),
          state: runningMap.containsKey(name)
              ? DeviceState.booted
              : DeviceState.shutdown,
        );
      }).toList();
    } on ProcessException catch (e) {
      log('AndroidDeviceService._listEmulators: emulator not runnable: $e');
      return [];
    } on DeviceListException {
      rethrow;
    } catch (e) {
      throw DeviceListException('emulator -list-avds failed: $e');
    }
  }

  /// Running emulators by AVD name. Throws a [DeviceListException] when
  /// `adb devices` fails: an empty map would list every running emulator
  /// as shut down.
  Future<Map<String, String>> _getRunningAvdMap() async {
    if (!_hasAdb) return {};

    try {
      final result = await _exec.run(
        adbPath,
        arguments: ['devices'],
        priority: CommandPriority.background,
        timeout: _deviceListTimeout,
      );
      if (!result.success) throw _listFailure('adb devices', result);

      final serials = result.stdout
          .split('\n')
          .skip(1)
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty && l.contains('device'))
          .map((l) => l.split('\t').first)
          .where((s) => s.startsWith('emulator-'))
          .toList();

      final map = <String, String>{};

      await Future.wait(
        serials.map((serial) async {
          try {
            final nameResult = await _exec.run(
              adbPath,
              arguments: ['-s', serial, 'emu', 'avd', 'name'],
              priority: CommandPriority.background,
              timeout: _deviceListTimeout,
            );
            if (nameResult.success) {
              final name = nameResult.stdout.split('\n').first.trim();
              if (name.isNotEmpty) {
                map[name] = serial;
              }
            }
          } catch (_) {}
        }),
      );
      return map;
    } on ProcessException catch (e) {
      log('AndroidDeviceService._getRunningAvdMap: adb not runnable: $e');
      return {};
    } on DeviceListException {
      rethrow;
    } catch (e) {
      throw DeviceListException('adb devices failed: $e');
    }
  }

  /// Starts the emulator and returns once it is up, without waiting for it
  /// to exit.
  ///
  /// The emulator runs in its own process group (Ctrl+C on the caller does
  /// not stop it) and outlives the caller, so it does not go through
  /// [CommandExec], which waits for exit. On Windows it gets a hidden
  /// console of its own (see [emulatorStartMode]). If it exits within the
  /// launch grace period (5 s), or cannot be started at all, throws an
  /// [EmulatorLaunchException] with its error output.
  ///
  /// Adds [hostGpuArgs] when the launch is headless or on macOS, unless the
  /// caller passes `-gpu` or the AVD sets its own GPU mode (see
  /// [usesAutoGpu]).
  @override
  Future<void> launchDevice({
    required String deviceId,
    List<String> additionalArgs = const [],
    bool headless = false,
  }) async {
    final hostGpu =
        (headless || _isMacOS) &&
        // The caller's own `-gpu` wins; a set would merge the two values.
        !additionalArgs.contains('-gpu') &&
        await usesAutoGpu(deviceId);
    // A set: `-no-audio` may come from both headless and the caller.
    final launchArgs = {
      '@$deviceId',
      if (headless) ...headlessArgs,
      if (hostGpu) ...hostGpuArgs,
      ...additionalArgs,
    }.toList();
    final Process process;
    try {
      process = await _startProcess(
        emulatorPath,
        launchArgs,
        mode: emulatorStartMode(isWindows: _isWindows),
      );
    } on ProcessException catch (e) {
      throw EmulatorLaunchException(
        deviceId,
        'Could not start ${e.executable}: ${e.message}',
      );
    }
    unawaited(process.stdin.close().catchError((_) {}));

    // A detached process has no exit code: both pipes closing within the
    // grace period means the emulator exited.
    final output = StringBuffer();
    final closed = [Completer<void>(), Completer<void>()];
    final subscriptions = [
      for (final (i, stream) in [process.stdout, process.stderr].indexed)
        stream
            .transform(systemEncoding.decoder)
            .listen(
              output.write,
              onError: (_) {},
              onDone: closed[i].complete,
              cancelOnError: false,
            ),
    ];
    final exited = await Future.wait([
      for (final c in closed) c.future,
    ]).then((_) => true).timeout(_launchGracePeriod, onTimeout: () => false);
    // Let go of the pipes so this process can exit; the emulator does not
    // need a reader and keeps running.
    for (final subscription in subscriptions) {
      await subscription.cancel();
    }
    if (exited) {
      throw EmulatorLaunchException(deviceId, launchError(output.toString()));
    }
  }

  /// How [launchDevice] starts the emulator. Detached elsewhere, so it is
  /// not in the caller's process group. On Windows, Dart starts a detached
  /// process without any console, and the emulator's `netsimd.exe` (a
  /// console program) then opens a visible console window of its own. An
  /// attached start there gives the emulator a hidden console
  /// (`CREATE_NO_WINDOW`) that netsimd shares; Windows does not end a
  /// child when its parent exits, so the emulator still outlives the
  /// caller.
  static ProcessStartMode emulatorStartMode({required bool isWindows}) =>
      isWindows ? ProcessStartMode.normal : ProcessStartMode.detachedWithStdio;

  /// The error to show for an emulator that exited at launch: its `FATAL` /
  /// `ERROR` lines without the level prefix, else the last lines it printed.
  static String launchError(String output) {
    final lines = output
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    final errors = [
      for (final line in lines)
        if (_launchErrorLine.firstMatch(line) case final m?) m.group(1)!.trim(),
    ];
    if (errors.isNotEmpty) return errors.join('\n');
    if (lines.isEmpty) return 'The emulator exited right after starting';
    return lines.skip(lines.length > 5 ? lines.length - 5 : 0).join('\n');
  }

  static final RegExp _launchErrorLine = RegExp(r'^(?:FATAL|ERROR)\s*\|(.*)$');

  /// Emulator flags added by `headless`: no window, audio or boot animation,
  /// so many emulators fit at once while something else shows the screen.
  static const headlessArgs = ['-no-window', '-no-audio', '-no-boot-anim'];

  /// GPU flags [launchDevice] adds to headless launches and to every launch
  /// on macOS. `-gpu auto` picks software rendering without a window
  /// (lavapipe, ~5 fps instead of ~55 when streamed) and, on macOS, for
  /// API 37+ AVDs, which then hang and crash shortly after boot. One mode
  /// for windowed and headless launches also keeps the quick-boot snapshot
  /// valid: a renderer change forces a cold boot.
  static const hostGpuArgs = ['-gpu', 'host'];

  /// Former name of [hostGpuArgs].
  @Deprecated('Use hostGpuArgs')
  static const headlessGpuArgs = hostGpuArgs;

  /// Whether the AVD [name] leaves the GPU mode to the emulator:
  /// `hw.gpu.mode` in its `config.ini` is `auto` or missing, and
  /// `hw.gpu.enabled` is not `no`. Also `true` when the config cannot be
  /// read. A mode set in Android Studio (e.g. `swiftshader_indirect`) is
  /// kept.
  Future<bool> usesAutoGpu(String name) async {
    final ini = File('$avdHome/$name.ini');
    try {
      if (!ini.existsSync()) return true;
      final config = File('${(await _avdDir(ini, name)).path}/config.ini');
      if (!config.existsSync()) return true;
      final values = {
        for (final line in await config.readAsLines())
          if (line.split('=') case [final key, final value])
            key.trim(): value.trim(),
      };
      final mode = values['hw.gpu.mode'];
      return values['hw.gpu.enabled'] != 'no' &&
          (mode == null || mode == 'auto');
    } on FileSystemException {
      return true;
    }
  }

  /// Runs `adb connect [host]`.
  Future<AdbConnectResult> connectDevice(String host) async {
    try {
      final result = await _exec.run(
        adbPath,
        arguments: ['connect', host],
        timeout: _wirelessTimeout,
        priority: CommandPriority.interactive,
      );
      final output = result.stdout.trim();

      if (output.contains('connected to') ||
          output.contains('already connected')) {
        return AdbConnectResult(success: true, message: output);
      }
      return AdbConnectResult(
        success: false,
        message: result.stderr.isNotEmpty ? result.stderr : output,
      );
    } on TimeoutException catch (e) {
      return AdbConnectResult(
        success: false,
        message: 'Timed out after ${e.duration?.inSeconds ?? '?'} s',
      );
    } catch (e) {
      return AdbConnectResult(success: false, message: e.toString());
    }
  }

  /// Runs `adb disconnect [host]`.
  Future<bool> disconnectDevice(String host) async {
    try {
      final result = await _exec.run(
        adbPath,
        arguments: ['disconnect', host],
        timeout: _wirelessTimeout,
        priority: CommandPriority.interactive,
      );
      return result.success;
    } catch (_) {
      return false;
    }
  }

  /// Enables `adb tcpip` on [serial].
  Future<bool> enableTcpIp(String serial, {int port = 5555}) async {
    try {
      final result = await _exec.run(
        adbPath,
        arguments: ['-s', serial, 'tcpip', port.toString()],
      );
      return result.success;
    } catch (_) {
      return false;
    }
  }

  /// Host cameras the emulator can use as `webcam<N>` camera sources,
  /// from `emulator -webcam-list`; empty when it fails.
  Future<List<({String id, String name})>> listWebcams() async {
    try {
      final result = await _exec.run(emulatorPath, arguments: ['-webcam-list']);
      return [
        for (final m in RegExp(
          r"Camera '(webcam\d+)' is connected to device '([^']*)'",
        ).allMatches(result.stdout))
          (id: m.group(1)!, name: m.group(2)!),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Reads the device LAN IP via `ip route` / `ifconfig`.
  Future<String?> getDeviceIpAddress(String serial) async {
    try {
      final result = await _exec.run(
        adbPath,
        arguments: ['-s', serial, 'shell', 'ip', 'route'],
      );

      if (result.success) {
        final match = RegExp(
          r'src\s+(\d+\.\d+\.\d+\.\d+)',
        ).firstMatch(result.stdout);
        if (match != null) {
          return match.group(1);
        }
      }

      final ifconfig = await _exec.run(
        adbPath,
        arguments: ['-s', serial, 'shell', 'ifconfig', 'wlan0'],
      );

      if (ifconfig.success) {
        final match = RegExp(
          r'inet addr:(\d+\.\d+\.\d+\.\d+)',
        ).firstMatch(ifconfig.stdout);
        if (match != null) {
          return match.group(1);
        }
      }

      return null;
    } catch (_) {
      return null;
    }
  }

  /// Wireless debugging info when the device SDK is 30+.
  Future<WirelessPairingInfo?> getWirelessPairingInfo(String serial) async {
    try {
      final versionResult = await _exec.run(
        adbPath,
        arguments: ['-s', serial, 'shell', 'getprop', 'ro.build.version.sdk'],
      );

      if (!versionResult.success) return null;

      final sdkVersion = int.tryParse(versionResult.stdout.trim()) ?? 0;
      if (sdkVersion < 30) {
        return null;
      }

      final ip = await getDeviceIpAddress(serial);
      if (ip == null) return null;

      return WirelessPairingInfo(
        deviceIp: ip,
        defaultPort: 5555,
        supportsWirelessDebugging: true,
      );
    } catch (_) {
      return null;
    }
  }

  /// Runs `adb pair [host] [pairingCode]`.
  Future<AdbConnectResult> pairDevice(String host, String pairingCode) async {
    try {
      final result = await _exec.run(
        adbPath,
        arguments: ['pair', host, pairingCode],
        timeout: _pairTimeout,
        priority: CommandPriority.interactive,
      );

      final output = result.stdout.trim();
      if (output.contains('Successfully paired') || result.success) {
        return AdbConnectResult(success: true, message: output);
      }
      return AdbConnectResult(
        success: false,
        message: result.stderr.isNotEmpty ? result.stderr : output,
      );
    } on TimeoutException catch (e) {
      return AdbConnectResult(
        success: false,
        message: 'Timed out after ${e.duration?.inSeconds ?? '?'} s',
      );
    } catch (e) {
      return AdbConnectResult(success: false, message: e.toString());
    }
  }

  /// `Android 15` from the AVD's `<name>.ini` (`target=android-35`); plain
  /// `Android` when it cannot be read.
  String _avdPlatform(String name) {
    try {
      final target = File('$avdHome/$name.ini')
          .readAsLinesSync()
          .map((l) => l.trim())
          .where((l) => l.startsWith('target='))
          .firstOrNull;
      return androidPlatformName(target?.substring('target='.length));
    } on FileSystemException {
      return 'Android';
    }
  }

  /// Booted hardware with its Android version (`ro.build.version.release`).
  Future<List<Device>> _withVersions(List<Device> devices) => Future.wait([
    for (final d in devices)
      if (d.state != DeviceState.booted)
        Future.value(d)
      else
        _exec
            .run(
              adbPath,
              arguments: [
                '-s',
                d.id,
                'shell',
                'getprop',
                'ro.build.version.release',
              ],
              priority: CommandPriority.background,
              timeout: _deviceListTimeout,
            )
            .then(
              (r) => r.success && r.stdout.trim().isNotEmpty
                  ? Device.android(
                      id: d.id,
                      name: d.name,
                      platform: 'Android ${r.stdout.trim()}',
                      state: d.state,
                      type: d.type,
                    )
                  : d,
              onError: (Object _) => d,
            ),
  ]);

  @override
  Future<List<Device>> getPhysicalDevices() async {
    try {
      final result = await _exec.run(
        adbPath,
        arguments: ['devices', '-l'],
        priority: CommandPriority.background,
        timeout: _deviceListTimeout,
      );
      if (!result.success) throw _listFailure('adb devices', result);

      final stdout = result.stdout;

      final rawDevices = stdout
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty)
          .where((l) => l != 'List of devices attached')
          .where((l) => !l.startsWith('*'))
          .where((l) => !l.startsWith('daemon'))
          .where((l) => !l.startsWith('adb-'))
          .where((l) => !l.startsWith('emulator-'))
          .where((l) {
            final parts = l.split(RegExp(r'\s+'));
            return parts.length >= 2 &&
                !(parts.length >= 3 &&
                    parts[1] == 'no' &&
                    parts[2].startsWith('permissions')) &&
                _physicalDeviceIdPattern.hasMatch(parts.first);
          });

      final devices = rawDevices
          .map((line) {
            final parts = line.split(RegExp(r'\s+'));
            final id = parts.isNotEmpty ? parts.first : '';
            final adbState = parts.length > 1 ? parts[1] : '';

            var name = id;
            for (final part in parts) {
              if (part.startsWith('model:')) {
                name = part.substring(6).replaceAll('_', ' ');
                break;
              }
            }

            return Device.android(
              id: id,
              name: name,
              type: DeviceType.physical,
              state: switch (adbState) {
                'device' => DeviceState.booted,
                'unauthorized' ||
                'offline' ||
                'recovery' ||
                'sideload' => DeviceState.booting,
                _ => DeviceState.shutdown,
              },
            );
          })
          .where((d) => d.id.isNotEmpty)
          .toList();
      return await _withVersions(devices);
    } on ProcessException catch (e) {
      log('AndroidDeviceService.getPhysicalDevices: adb not runnable: $e');
      return [];
    } on DeviceListException {
      rethrow;
    } catch (e) {
      throw DeviceListException('adb devices failed: $e');
    }
  }

  /// Directory holding `<name>.ini` + `<name>.avd`: `ANDROID_AVD_HOME`,
  /// else `ANDROID_USER_HOME/avd`, else `~/.android/avd`.
  String get avdHome {
    final avdHome = _env['ANDROID_AVD_HOME'];
    if (avdHome != null && avdHome.isNotEmpty) return avdHome;
    final userHome = _env['ANDROID_USER_HOME'];
    if (userHome != null && userHome.isNotEmpty) return '$userHome/avd';
    final home = _env[_isWindows ? 'USERPROFILE' : 'HOME'] ?? '';
    return '$home/.android/avd';
  }

  /// Deletes the AVD [deviceId] (its name) by removing its `.ini` and the
  /// directory the `.ini` points to, as `avdmanager delete avd` does.
  ///
  /// ponytail: files instead of `avdmanager`, which needs a Java runtime
  /// that GUI apps often cannot find.
  @override
  Future<bool> deleteSimulator({required String deviceId}) async {
    final ini = File('$avdHome/$deviceId.ini');
    if (!ini.existsSync()) return false;
    try {
      final avdDir = await _avdDir(ini, deviceId);
      if (avdDir.existsSync()) await avdDir.delete(recursive: true);
      await ini.delete();
      return true;
    } catch (e) {
      log('AndroidDeviceService.deleteSimulator error: $e');
      return false;
    }
  }

  /// What Android Studio's Wipe Data removes: the emulator recreates
  /// userdata from the system image on the next boot.
  static const _wipedFiles = [
    'userdata-qemu.img',
    'userdata-qemu.img.qcow2',
    'cache.img',
    'cache.img.qcow2',
    'snapshots',
  ];

  @override
  Future<bool> wipeData({required String deviceId}) async {
    final ini = File('$avdHome/$deviceId.ini');
    if (!ini.existsSync()) return false;
    try {
      final avdDir = await _avdDir(ini, deviceId);
      for (final name in _wipedFiles) {
        final path = '${avdDir.path}/$name';
        switch (FileSystemEntity.typeSync(path)) {
          case FileSystemEntityType.directory:
            await Directory(path).delete(recursive: true);
          case FileSystemEntityType.file:
            await File(path).delete();
          default:
        }
      }
      return true;
    } catch (e) {
      log('AndroidDeviceService.wipeData error: $e');
      return false;
    }
  }

  /// The AVD directory from `path=` in its [ini], else the default.
  Future<Directory> _avdDir(File ini, String deviceId) async {
    final pathLine = (await ini.readAsLines())
        .map((l) => l.trim())
        .where((l) => l.startsWith('path='))
        .firstOrNull;
    return Directory(
      pathLine?.substring('path='.length) ?? '$avdHome/$deviceId.avd',
    );
  }

  @override
  Future<bool> shutdownSimulator({required String deviceId}) async {
    try {
      final result = await _exec.run(
        adbPath,
        arguments: ['-s', deviceId, 'emu', 'kill'],
        // `adb emu` talks to the emulator console, which a hung emulator
        // never answers.
        timeout: const Duration(seconds: 15),
        priority: CommandPriority.interactive,
      );
      return result.success;
    } catch (e) {
      return false;
    }
  }
}

/// `Android 15` for an SDK [target] such as `android-35` (or `35`); the API
/// level when the version is not known yet; plain `Android` without one.
String androidPlatformName(String? target) {
  const versions = {
    21: '5.0',
    22: '5.1',
    23: '6',
    24: '7.0',
    25: '7.1',
    26: '8.0',
    27: '8.1',
    28: '9',
    29: '10',
    30: '11',
    31: '12',
    32: '12L',
    33: '13',
    34: '14',
    35: '15',
    36: '16',
  };
  final api = int.tryParse(
    RegExp(r'(\d+)').firstMatch(target ?? '')?.group(1) ?? '',
  );
  if (api == null) return 'Android';
  return switch (versions[api]) {
    final v? => 'Android $v',
    _ => 'Android API $api',
  };
}

/// A [DeviceListException] for [command] exiting with [result]'s code,
/// carrying its stderr.
DeviceListException _listFailure(String command, CommandResult result) {
  final stderr = result.stderr.trim();
  return DeviceListException(
    '$command exited with ${result.exitCode}'
    '${stderr.isEmpty ? '' : ': $stderr'}',
  );
}
