import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_app/src/maestro/maestro_runner.dart';
import 'package:simutil_app/src/scenarios/scenario_runs_cubit.dart';

void main() {
  group('resolveBinary', () {
    test('finds the default install on Windows (a .bat under USERPROFILE)', () {
      const bat = r'C:\Users\me\.maestro\bin\maestro.bat';
      expect(
        MaestroRunner.resolveBinary(
          environment: {'USERPROFILE': r'C:\Users\me'},
          isWindows: true,
          exists: (path) => path == bat,
        ),
        bat,
      );
    });

    test('runs maestro.bat from PATH on Windows', () {
      expect(
        MaestroRunner.resolveBinary(
          environment: const {},
          isWindows: true,
          exists: (_) => false,
        ),
        'maestro.bat',
      );
    });

    test('finds the default install under HOME elsewhere', () {
      expect(
        MaestroRunner.resolveBinary(
          environment: {'HOME': '/Users/me'},
          isWindows: false,
          exists: (path) => path == '/Users/me/.maestro/bin/maestro',
        ),
        '/Users/me/.maestro/bin/maestro',
      );
    });

    test('MAESTRO wins', () {
      expect(
        MaestroRunner.resolveBinary(
          environment: {'MAESTRO': '/opt/m', 'HOME': '/Users/me'},
          isWindows: false,
          exists: (_) => true,
        ),
        '/opt/m',
      );
    });
  });

  test('a second run is refused without hiding the running one', () async {
    final runs = ScenarioRunsCubit();
    // The first run claims the slot before its first await.
    final maestro = MaestroRunner(binary: 'maestro-not-installed');
    final first = runs.runFlow(maestro, 'appId: a\n---\n- back\n', {
      'd1': 'One',
    });

    await expectLater(
      runs.runFlow(maestro, 'appId: b\n---\n- back\n', {'d2': 'Two'}),
      throwsStateError,
    );
    expect(runs.stateValue, hasLength(1));
    expect(runs.stateValue.first.source, contains('appId: a'));

    await first.then((_) {}, onError: (Object _) {});
    await runs.close();
  });
}
