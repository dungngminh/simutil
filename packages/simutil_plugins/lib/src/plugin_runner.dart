import 'dart:io';

import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_plugins/src/models/plugin_config.dart';

/// Outcome of launching a plugin command.
final class PluginRunResult {
  /// Creates a run outcome with [success] and [message].
  const PluginRunResult({
    required this.success,
    required this.message,
    this.exitCode,
  });

  /// Whether the command launched (detached) or exited with `0` (inherit).
  final bool success;

  /// Exit code of an `inherit` command; `null` for detached launches and
  /// launch failures.
  final int? exitCode;

  /// Human-readable status or error message.
  final String message;
}

/// Starts a plugin command; `Process.start` by default.
typedef PluginProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      ProcessStartMode mode,
      bool runInShell,
    });

/// Runs plugin commands as external processes and probes their availability.
abstract interface class PluginRunner {
  /// Default runner: probes through [commandExec], launches with
  /// `Process.start` so GUI / long-running tools outlive the call.
  /// [isWindows] and [startProcess] are test seams.
  factory PluginRunner(
    CommandExec commandExec, {
    bool? isWindows,
    PluginProcessStarter? startProcess,
  }) = _ProcessPluginRunner;

  /// Whether the underlying executable for [plugin]/[command] is installed.
  Future<bool> isAvailable(PluginConfig plugin, PluginCommandConfig command);

  /// Launches [command] for [device], resolving argument templates.
  ///
  /// Detached commands return once started. Inherit commands complete when
  /// the process exits and report its exit code.
  Future<PluginRunResult> run(PluginCommandConfig command, Device? device);
}

final class _ProcessPluginRunner implements PluginRunner {
  _ProcessPluginRunner(
    this._commandExec, {
    bool? isWindows,
    PluginProcessStarter? startProcess,
  }) : _isWindows = isWindows ?? Platform.isWindows,
       _start = startProcess ?? Process.start;

  final CommandExec _commandExec;
  final bool _isWindows;
  final PluginProcessStarter _start;

  @override
  Future<bool> isAvailable(
    PluginConfig plugin,
    PluginCommandConfig command,
  ) async {
    final check = command.availability ?? plugin.availability;
    if (check == null) return _isInstalled(command.command);
    return _probe(check.command, check.args);
  }

  /// Whether [executable] exists, without running it: a GUI tool would
  /// start (and hold a queue slot) on `--version`, and BSD tools such as
  /// `open` reject that flag.
  Future<bool> _isInstalled(String executable) async {
    if (executable.contains('/') || executable.contains(r'\')) {
      return _isExecutableFile(executable);
    }
    return _probe(_isWindows ? 'where' : 'which', [executable]);
  }

  /// A regular file, executable on POSIX. Async and bounded, so a stalled
  /// filesystem does not block the UI isolate.
  static Future<bool> _isExecutableFile(String path) async {
    try {
      final stat = await File(path).stat().timeout(_probeTimeout);
      if (stat.type != FileSystemEntityType.file) return false;
      return Platform.isWindows || stat.mode & 0x49 != 0; // any x bit
    } catch (_) {
      return false;
    }
  }

  /// A probe that hangs counts as unavailable.
  static const _probeTimeout = Duration(seconds: 10);

  Future<bool> _probe(String executable, List<String> args) async {
    try {
      final result = await _commandExec.run(
        executable,
        arguments: args,
        timeout: _probeTimeout,
        priority: CommandPriority.background,
      );
      return result.success;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<PluginRunResult> run(
    PluginCommandConfig command,
    Device? device,
  ) async {
    final args = command.resolveArgs(device);
    try {
      final shell = _isWindows && await _isBatchFile(command.command);
      switch (command.mode) {
        case PluginRunMode.detached:
          await _start(
            command.command,
            args,
            mode: ProcessStartMode.detached,
            runInShell: shell,
          );
          return PluginRunResult(
            success: true,
            message: '${command.label} started',
          );
        case PluginRunMode.inherit:
          final process = await _start(
            command.command,
            args,
            mode: ProcessStartMode.inheritStdio,
            runInShell: shell,
          );
          final exitCode = await process.exitCode;
          return PluginRunResult(
            success: exitCode == 0,
            message: exitCode == 0
                ? '${command.label} finished'
                : '${command.label} exited with code $exitCode',
            exitCode: exitCode,
          );
      }
    } catch (e) {
      return PluginRunResult(
        success: false,
        message: 'Failed to run ${command.label}: $e',
      );
    }
  }

  /// Whether [executable] is a batch file on Windows (e.g. VS Code's
  /// `code.cmd`, `npx.cmd`), which Windows only runs through `cmd.exe`: it
  /// starts other files directly and adds only `.exe` to a bare name, while
  /// [isAvailable] (via `where`) finds `.cmd` / `.bat` too.
  Future<bool> _isBatchFile(String executable) async {
    bool batch(String path) {
      final lower = path.toLowerCase();
      return lower.endsWith('.cmd') || lower.endsWith('.bat');
    }

    if (batch(executable)) return true;
    if (executable.contains('/') || executable.contains(r'\')) return false;
    try {
      final result = await _commandExec.run(
        'where',
        arguments: [executable],
        timeout: _probeTimeout,
        priority: CommandPriority.background,
      );
      if (!result.success) return false;
      final found = [
        for (final line in result.stdout.split('\n'))
          if (line.trim().isNotEmpty) line.trim().toLowerCase(),
      ];
      // An `.exe` runs directly, as before.
      return !found.any((path) => path.endsWith('.exe')) && found.any(batch);
    } catch (_) {
      return false;
    }
  }
}
