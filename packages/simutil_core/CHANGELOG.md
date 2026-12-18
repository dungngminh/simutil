# Changelog

## 1.6.0

- `DeviceListException`: `DeviceService.getSimulators` /
  `getPhysicalDevices` document throwing it when the platform tool is
  installed but listing fails, and returning an empty list only when the
  tooling is missing, so callers can tell a failed lookup from no devices.
  `FakeDeviceService.listError` makes both throw it.

## 1.5.0

- `DeviceClipboard`: a mixin for a `DeviceSession` that shares text with
  the device clipboard (`clipboard` stream of copied text, `copy()`,
  `selectAll()`, `paste(text)`); implementations report copies with
  `reportCopy` and end the stream with `closeClipboard`.

## 1.4.0

- `DeviceLaunchException`: the common type for a simulator or emulator
  that does not start (`deviceId`, `message`); platform packages extend
  it, and `DeviceService.launchDevice` documents throwing it.
- `CommandExec.isolate` (`IsolateRunner`) fails a timed-out command with a
  `TimeoutException` (with its `duration`) and a command that cannot start
  with a `ProcessException`, as `CommandExec.run` documents. Both used to
  arrive as a plain `Exception` with the text, so `on TimeoutException`
  handlers never ran.

## 1.3.0

- `DeviceAutomation.install(device, path)` installs an app package on a
  device.

## 1.2.0

- `DeviceService.wipeData({deviceId})`: erase a shut-down simulator /
  emulator's data. `FakeDeviceService.wiped` records the calls.

## 1.1.0

- `DeviceSession` interface for live device screens: `SessionStatus`
  (`SessionConnecting` / `SessionLive` / `SessionFailed`), `TouchPhase`,
  `DeviceButton` (back, home, recents, lock, volume up / down), input
  repair and screen recording.
- `DeviceService.launchDevice` takes `headless` to start without a window.
- `DeviceService.deleteSimulator` deletes a shut-down simulator/emulator;
  `FakeDeviceService` records it in `deleted`.
- `CommandQueue` and `CommandPriority`: `IsolateRunner` now schedules
  processes with bounded concurrency (`maxConcurrent`, default processor
  count clamped to 2..6), runs `interactive` work before `normal` and
  `background`, always keeps one slot free from background work, promotes
  background work waiting over 2 s, and shares one result between identical
  queued/running `background` commands.
- `CommandExec.run` takes `priority`; `FakeCommandCall` records it.
- `DeviceService.watchDevices()` signals device changes so callers reload
  instead of polling; `FakeDeviceService.emitDeviceChange()` drives it in
  tests.
- `mergeStreams` merges change streams; `reconnecting` keeps a long-lived
  watcher alive with exponential backoff.
- `DeviceAutomation` interface (launch an app fresh, optionally with
  `clearState`; type text; read the accessibility tree) with `UiElement` (label, id, value, role, normalized
  frame, opaque `handle`), `DeviceAutomation.tapElement` for native taps,
  and `findElement` (exact match first, then contains; `index`
  picks among several).
- `Device.android` takes an optional `platform` (e.g. `Android 15`).

## 1.0.0

- Initial release, extracted from the `simutil` app.
- `CommandExec()` runs commands in-process; `CommandExec.isolate(runner)`
  runs them on an `IsolateRunner` background isolate.
- `CommandExec()` kills the process when `timeout` elapses.
- `CommandExec()` and `IsolateRunner` close the child's stdin, so commands
  that read stdin see EOF instead of hanging.
