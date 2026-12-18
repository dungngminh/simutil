import 'package:args/command_runner.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:simutil/src/cli/commands/upgrade_command.dart';
import 'package:simutil_shared/simutil_shared.dart';
import 'package:test/test.dart';

class _FakeChecker implements UpdateChecker {
  _FakeChecker(this.info, {this.offline = false});
  final UpdateInfo? info;
  final bool offline;
  bool? forced;

  @override
  Future<UpdateInfo?> check(String currentVersion, {bool force = false}) async {
    forced = force;
    if (offline) throw const UpdateCheckFailed();
    return info;
  }
}

class _RecordingLogger extends Logger {
  final lines = <String>[];

  final errors = <String>[];

  @override
  void info(String? message, {LogStyle? style}) => lines.add('$message');

  @override
  void err(String? message, {LogStyle? style}) => errors.add('$message');
}

void main() {
  late List<String> ran;
  late _RecordingLogger logger;

  Future<int?> upgrade(
    UpdateInfo? info, {
    bool isWindows = false,
    int exitCode = 0,
    _FakeChecker? checker,
  }) =>
      (CommandRunner<int>('simutil', '')..addCommand(
            UpgradeCommand(
              logger: logger,
              version: '1.0.0',
              updateChecker: checker ?? _FakeChecker(info),
              isWindows: isWindows,
              runShell: (command) async {
                ran.add(command);
                return exitCode;
              },
            ),
          ))
          .run(['upgrade']);

  setUp(() {
    ran = [];
    logger = _RecordingLogger();
  });

  const brew = UpdateInfo(
    latestVersion: '1.2.0',
    source: InstallSource.homebrew,
  );

  test('runs the channel upgrade command with a forced check', () async {
    final checker = _FakeChecker(brew);
    expect(await upgrade(brew, checker: checker), 0);
    expect(checker.forced, isTrue);
    expect(ran, ['brew upgrade dungngminh/simutil/simutil']);
  });

  test('propagates a failed upgrade exit code', () async {
    expect(await upgrade(brew, exitCode: 3), 3);
  });

  test('does nothing when up to date', () async {
    expect(await upgrade(null), 0);
    expect(ran, isEmpty);
  });

  test('fails instead of claiming up to date when offline', () async {
    final checker = _FakeChecker(null, offline: true);
    expect(await upgrade(null, checker: checker), 1);
    expect(ran, isEmpty);
    expect(logger.errors.single, contains('Could not check'));
    expect(logger.lines.join(), isNot(contains('up to date')));
  });

  test('source checkouts only print the releases link', () async {
    await upgrade(
      const UpdateInfo(latestVersion: '1.2.0', source: InstallSource.source),
    );
    expect(ran, isEmpty);
    expect(logger.lines.single, contains(simutilReleasesUrl));
  });

  test('Windows prints the real install command', () async {
    await upgrade(
      const UpdateInfo(
        latestVersion: '1.2.0',
        source: InstallSource.powershell,
      ),
      isWindows: true,
    );
    expect(ran, isEmpty);
    expect(
      logger.lines.single,
      contains(InstallSource.powershell.upgradeCommand),
    );
    expect(logger.lines.single, isNot(contains('simutil upgrade')));
  });
}
