import 'package:flutter_test/flutter_test.dart';
import 'package:simutil_app/src/automation/app_automation.dart';
import 'package:simutil_app/src/stream/ios/ios_sim_session.dart';
import 'package:simutil_core/simutil_core.dart';
import 'package:simutil_core/testing.dart';

/// Answers accessibility snapshots from [snapshots] in turn (the last one
/// repeats) and records the element it was asked to press.
class _FakeSimSession implements IosSimSession {
  _FakeSimSession(this.snapshots);

  final List<List<UiElement>> snapshots;
  UiElement? pressed;
  var _next = 0;

  @override
  Future<List<UiElement>> accessibilityElements() async =>
      snapshots[_next < snapshots.length - 1 ? _next++ : _next];

  @override
  Future<bool> pressElement(UiElement element) async {
    pressed = element;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoAutomation implements DeviceAutomation {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  UiElement button(
    int handle,
    double top, {
    String label = 'Delete',
    String value = '',
  }) => UiElement(
    label: label,
    value: value,
    role: 'button',
    left: 0.1,
    top: top,
    right: 0.9,
    bottom: top + 0.05,
    handle: handle,
  );

  test('taps the element it was given, not its first namesake', () async {
    final first = button(1, 0.2);
    final second = button(2, 0.6);
    final session = _FakeSimSession([
      [first, second],
    ]);
    final automation = AppAutomation(
      android: _NoAutomation(),
      ios: _NoAutomation(),
      iosSession: (_) => session,
    );

    // A query with index 1 found the second "Delete" button.
    expect(await automation.tapElement(testIosSimulator(), second), isTrue);
    expect(session.pressed?.handle, 2);
  });

  test('an element without label or id keeps its own position', () async {
    final field = button(3, 0.7, label: '');
    final session = _FakeSimSession([
      [button(4, 0.1, label: ''), field],
    ]);
    final automation = AppAutomation(
      android: _NoAutomation(),
      ios: _NoAutomation(),
      iosSession: (_) => session,
    );

    expect(await automation.tapElement(testIosSimulator(), field), isTrue);
    expect(session.pressed?.handle, 3);
  });

  test('look-alikes moving together keep the chosen one', () async {
    // A sheet slides up by 0.4: the second "Delete" ends up where the first
    // one was found, so nearest-position would pick it.
    final found = [button(1, 0.6), button(2, 0.8)];
    final session = _FakeSimSession([
      found,
      [button(3, 0.4), button(4, 0.6)],
      [button(5, 0.2), button(6, 0.4)],
    ]);
    final automation = AppAutomation(
      android: _NoAutomation(),
      ios: _NoAutomation(),
      iosSession: (_) => session,
    );

    final elements = await automation.elements(testIosSimulator());
    expect(
      await automation.tapElement(testIosSimulator(), elements[0]),
      isTrue,
    );
    expect(session.pressed?.handle, 5);
  });

  test('look-alikes that swap places keep the chosen one by value', () async {
    // Two unlabeled fields found by their value trade places in the tree:
    // its rank now points at the other one, its unique value does not.
    UiElement field(int handle, double top, String value) =>
        button(handle, top, label: '', value: value);
    final found = [field(1, 0.2, '10'), field(2, 0.6, '20')];
    final session = _FakeSimSession([
      found,
      [field(4, 0.2, '20'), field(3, 0.6, '10')],
    ]);
    final automation = AppAutomation(
      android: _NoAutomation(),
      ios: _NoAutomation(),
      iosSession: (_) => session,
    );

    final elements = await automation.elements(testIosSimulator());
    expect(
      await automation.tapElement(testIosSimulator(), elements[0]),
      isTrue,
    );
    expect(session.pressed?.handle, 3);
  });

  test('follows the value it has now, not the one it was found with', () async {
    // A's value changes while it settles; B takes A's old value.
    UiElement field(int handle, double top, String value) =>
        button(handle, top, label: '', value: value);
    final session = _FakeSimSession([
      [field(1, 0.2, '10'), field(2, 0.6, '20')],
      [field(3, 0.3, '30'), field(4, 0.6, '20')],
      [field(5, 0.4, '30'), field(6, 0.6, '10')],
    ]);
    final automation = AppAutomation(
      android: _NoAutomation(),
      ios: _NoAutomation(),
      iosSession: (_) => session,
    );

    final elements = await automation.elements(testIosSimulator());
    expect(
      await automation.tapElement(testIosSimulator(), elements[0]),
      isTrue,
    );
    expect(session.pressed?.handle, 5);
  });

  test('a value shared where it was found does not override rank', () async {
    // Both start as "10"; A changes to "20", leaving B the only "10".
    UiElement field(int handle, double top, String value) =>
        button(handle, top, label: '', value: value);
    final session = _FakeSimSession([
      [field(1, 0.2, '10'), field(2, 0.6, '10')],
      [field(3, 0.2, '20'), field(4, 0.6, '10')],
    ]);
    final automation = AppAutomation(
      android: _NoAutomation(),
      ios: _NoAutomation(),
      iosSession: (_) => session,
    );

    final elements = await automation.elements(testIosSimulator());
    expect(
      await automation.tapElement(testIosSimulator(), elements[0]),
      isTrue,
    );
    expect(session.pressed?.handle, 3);
  });
}
