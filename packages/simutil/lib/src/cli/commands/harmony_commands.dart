import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:simutil/src/cli/cli_device_services.dart';
import 'package:simutil/src/cli/cli_flags.dart';
import 'package:simutil/src/cli/commands/device_list_command.dart';
import 'package:simutil/src/cli/commands/simutil_command.dart';
import 'package:simutil_core/simutil_core.dart';

/// Parent for HarmonyOS commands (`simutil harmony …`).
class HarmonyCommand extends SimutilCommand {
  /// Creates the `harmony` command group.
  HarmonyCommand({super.logger, CliDeviceServices? services}) {
    final resolved = services ?? CliDeviceServices();
    addSubcommand(HarmonyListCommand(logger: logger, services: resolved));
    addSubcommand(HarmonyEmulatorCommand(logger: logger, services: resolved));
    addSubcommand(HarmonyScreenshotCommand(logger: logger, services: resolved));
    addSubcommand(HarmonyInstallCommand(logger: logger, services: resolved));
    addSubcommand(HarmonyLogsCommand(logger: logger, services: resolved));
  }

  @override
  String get name => 'harmony';

  @override
  String get description =>
      'HarmonyOS emulators and devices (hdc + DevEco CLI)';
}

/// `simutil harmony list`
class HarmonyListCommand extends DeviceListCommand {
  /// Creates the list subcommand.
  HarmonyListCommand({super.logger, super.services});

  @override
  String get name => 'list';

  @override
  String get sectionTitle => 'HarmonyOS devices';

  @override
  String get usage =>
      catalogUsage('harmony', 'simutil harmony list [options]', path: ['list']);

  @override
  ArgParser get argParser => configuredArgParser((parser) {
    parser.addFlag(
      'running',
      abbr: 'r',
      help: 'Show only running devices (-r, --running)',
      negatable: false,
    );
    addVerboseFlag(parser);
    addJsonOutputFlag(parser);
  });

  @override
  Future<List<Device>> fetchDevices(ArgResults args) =>
      deviceServices.listDevices(
        android: false,
        ios: false,
        harmony: true,
        emulator: true,
        physical: true,
        runningOnly: args['running'] == true,
      );
}

/// `simutil harmony emulator …`
class HarmonyEmulatorCommand extends SimutilCommand {
  /// Creates the `emulator` subgroup.
  HarmonyEmulatorCommand({super.logger, required CliDeviceServices services}) {
    addSubcommand(
      HarmonyEmulatorListCommand(logger: logger, services: services),
    );
    addSubcommand(
      HarmonyEmulatorCreateCommand(logger: logger, services: services),
    );
    addSubcommand(
      HarmonyEmulatorStartCommand(logger: logger, services: services),
    );
    addSubcommand(
      HarmonyEmulatorStopCommand(logger: logger, services: services),
    );
    addSubcommand(
      HarmonyEmulatorDeleteCommand(logger: logger, services: services),
    );
  }

  @override
  String get name => 'emulator';

  @override
  String get description => 'DevEco emulator instances';
}

/// `simutil harmony emulator list`
class HarmonyEmulatorListCommand extends DeviceListCommand {
  /// Creates the `list` subcommand.
  HarmonyEmulatorListCommand({super.logger, super.services});

  @override
  String get name => 'list';

  @override
  String get sectionTitle => 'HarmonyOS emulators';

  @override
  ArgParser get argParser => configuredArgParser((parser) {
    parser.addFlag(
      'running',
      abbr: 'r',
      help: 'Show only running instances (-r, --running)',
      negatable: false,
    );
    addVerboseFlag(parser);
    addJsonOutputFlag(parser);
  });

  @override
  Future<List<Device>> fetchDevices(ArgResults args) =>
      deviceServices.listDevices(
        android: false,
        ios: false,
        harmony: true,
        emulator: true,
        physical: false,
        runningOnly: args['running'] == true,
      );
}

/// `simutil harmony emulator create <name>`
class HarmonyEmulatorCreateCommand extends SimutilCommand {
  /// Creates the `create` subcommand.
  HarmonyEmulatorCreateCommand({
    super.logger,
    required CliDeviceServices services,
  }) : _services = services;

  final CliDeviceServices _services;

  @override
  String get name => 'create';

  @override
  String get description => 'Create a HarmonyOS emulator instance';

  @override
  ArgParser get argParser => configuredArgParser((parser) {
    parser
      ..addOption(
        'device-type',
        defaultsTo: 'Phone',
        valueHelp: 'type',
        help:
            'Phone, Foldable, WideFold, TripleFold, Tablet, 2in1, '
            '2in1 Foldable, Wearable, WearableKid, TV or Car',
      )
      ..addOption(
        'os-version',
        valueHelp: 'version',
        help:
            'Image version, e.g. "HarmonyOS 7.0.0(26.0.1)" (from '
            '`simutil harmony emulator list --json`)',
      )
      ..addOption('instance-path', valueHelp: 'path')
      ..addOption('image-root', valueHelp: 'path')
      ..addOption('screen-profile', valueHelp: 'model');
  });

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    if (rest.length != 1) {
      throw UsageException('Expected one instance name.', usage);
    }
    final osVersion = argResults!['os-version'] as String?;
    if (osVersion == null || osVersion.isEmpty) {
      throw UsageException('Missing --os-version.', usage);
    }
    try {
      await _services.harmonyService.createSimulator(
        name: rest.single,
        deviceType: argResults!['device-type'] as String,
        osVersion: osVersion,
        instancePath: argResults!['instance-path'] as String?,
        imageRoot: argResults!['image-root'] as String?,
        screenProfile: argResults!['screen-profile'] as String?,
      );
    } on ArgumentError catch (e) {
      logger.err(e.message.toString());
      return 1;
    } on StateError catch (e) {
      logger.err(e.message);
      return 1;
    }
    logger.success('Created ${rest.single}');
    return 0;
  }
}

/// `simutil harmony emulator start <name>`
class HarmonyEmulatorStartCommand extends SimutilCommand {
  /// Creates the `start` subcommand.
  HarmonyEmulatorStartCommand({
    super.logger,
    required CliDeviceServices services,
  }) : _services = services;

  final CliDeviceServices _services;

  @override
  String get name => 'start';

  @override
  List<String> get aliases => const ['launch'];

  @override
  String get description => 'Start a HarmonyOS emulator instance';

  @override
  ArgParser get argParser => configuredArgParser((parser) {
    parser.addFlag(
      'headless',
      help: 'Start without the emulator window.',
      negatable: false,
    );
  });

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    if (rest.length != 1) {
      throw UsageException('Expected one instance name.', usage);
    }
    try {
      await _services.harmonyService.launchDevice(
        deviceId: rest.single,
        headless: argResults!['headless'] == true,
      );
    } on DeviceLaunchException catch (e) {
      logger.err('Failed to start ${rest.single}: $e');
      return 1;
    }
    logger.success('Started ${rest.single}');
    return 0;
  }
}

/// `simutil harmony emulator stop <name>`
class HarmonyEmulatorStopCommand extends SimutilCommand {
  /// Creates the `stop` subcommand.
  HarmonyEmulatorStopCommand({
    super.logger,
    required CliDeviceServices services,
  }) : _services = services;

  final CliDeviceServices _services;

  @override
  String get name => 'stop';

  @override
  List<String> get aliases => const ['shutdown'];

  @override
  String get description => 'Stop a running HarmonyOS emulator instance';

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    if (rest.length != 1) {
      throw UsageException('Expected one instance name.', usage);
    }
    final ok = await _services.harmonyService.shutdownSimulator(
      deviceId: rest.single,
    );
    if (!ok) {
      logger.err('Failed to stop ${rest.single}');
      return 1;
    }
    logger.success('Stopped ${rest.single}');
    return 0;
  }
}

/// `simutil harmony emulator delete <name>`
class HarmonyEmulatorDeleteCommand extends SimutilCommand {
  /// Creates the `delete` subcommand.
  HarmonyEmulatorDeleteCommand({
    super.logger,
    required CliDeviceServices services,
  }) : _services = services;

  final CliDeviceServices _services;

  @override
  String get name => 'delete';

  @override
  String get description => 'Delete a shut-down HarmonyOS emulator instance';

  @override
  ArgParser get argParser => configuredArgParser((parser) {
    parser.addFlag(
      'yes',
      abbr: 'y',
      help: 'Skip the confirmation prompt (-y, --yes)',
      negatable: false,
    );
  });

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    if (rest.length != 1) {
      throw UsageException('Expected one instance name.', usage);
    }
    if (argResults!['yes'] != true &&
        !logger.confirm('Delete ${rest.single} and all of its data?')) {
      logger.info('Cancelled');
      return 1;
    }
    final ok = await _services.harmonyService.deleteSimulator(
      deviceId: rest.single,
    );
    if (!ok) {
      logger.err('Failed to delete ${rest.single}');
      return 1;
    }
    logger.success('Deleted ${rest.single}');
    return 0;
  }
}

/// `simutil harmony screenshot <device-id>`
class HarmonyScreenshotCommand extends SimutilCommand {
  /// Creates the `screenshot` subcommand.
  HarmonyScreenshotCommand({super.logger, CliDeviceServices? services})
    : _services = services ?? CliDeviceServices();

  final CliDeviceServices _services;

  @override
  String get name => 'screenshot';

  @override
  List<String> get aliases => const ['shot'];

  @override
  String get description => 'Capture a HarmonyOS device screenshot';

  @override
  ArgParser get argParser => configuredArgParser((parser) {
    parser.addOption(
      'output',
      abbr: 'o',
      valueHelp: 'path',
      help: 'File to write (default: ./simutil-harmony-<name>-<time>.png)',
    );
  });

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    if (rest.length != 1) {
      throw UsageException('Expected one device id.', usage);
    }
    final device = await _services.resolveDevice(
      rest.single,
      osHint: DeviceOs.harmony,
    );
    final bytes = await _services.harmonyService.screenshot(device.id);
    final path = argResults!['output'] as String? ?? _defaultPath(device.name);
    await File(path).writeAsBytes(bytes);
    logger.success('Saved $path');
    return 0;
  }

  static String _defaultPath(String name) {
    final stamp = DateTime.now().toIso8601String().replaceAll(':', '-');
    final safe = name.replaceAll(RegExp(r'[^\w.+-]+'), '-');
    return '${Directory.current.path}/simutil-harmony-$safe-$stamp.png';
  }
}

/// `simutil harmony install <device-id> <path>`
class HarmonyInstallCommand extends SimutilCommand {
  /// Creates the `install` subcommand.
  HarmonyInstallCommand({super.logger, CliDeviceServices? services})
    : _services = services ?? CliDeviceServices();

  final CliDeviceServices _services;

  @override
  String get name => 'install';

  @override
  String get description => 'Install a .hap on a HarmonyOS device';

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    if (rest.length != 2) {
      throw UsageException('Expected <device-id> <path>.', usage);
    }
    final device = await _services.resolveDevice(
      rest.first,
      osHint: DeviceOs.harmony,
    );
    try {
      await _services.harmonyService.install(
        deviceId: device.id,
        path: rest[1],
      );
    } on StateError catch (e) {
      logger.err(e.message);
      return 1;
    }
    logger.success('Installed ${rest[1]} on ${device.name}');
    return 0;
  }
}

/// `simutil harmony logs <device-id>`
class HarmonyLogsCommand extends SimutilCommand {
  /// Creates the `logs` subcommand.
  HarmonyLogsCommand({super.logger, CliDeviceServices? services})
    : _services = services ?? CliDeviceServices();

  final CliDeviceServices _services;

  @override
  String get name => 'logs';

  @override
  List<String> get aliases => const ['hilog'];

  @override
  String get description => 'Print recent HarmonyOS hilog lines';

  @override
  ArgParser get argParser => configuredArgParser((parser) {
    parser.addOption(
      'lines',
      abbr: 'n',
      defaultsTo: '200',
      valueHelp: 'count',
      help: 'How many buffered lines to print',
    );
  });

  @override
  Future<int> run() async {
    final rest = argResults!.rest;
    if (rest.length != 1) {
      throw UsageException('Expected one device id.', usage);
    }
    final device = await _services.resolveDevice(
      rest.single,
      osHint: DeviceOs.harmony,
    );
    final lines = int.tryParse(argResults!['lines'] as String) ?? 200;
    final logs = await _services.harmonyService.logs(device.id, lines: lines);
    stdout.write(logs);
    if (logs.isNotEmpty && !logs.endsWith('\n')) stdout.writeln();
    return 0;
  }
}
