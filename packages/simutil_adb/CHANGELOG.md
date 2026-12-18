# Changelog

## 1.7.1

- `AndroidDeviceService.launchDevice` starts the emulator attached on
  Windows (new `AndroidDeviceService.emulatorStartMode`). A detached
  start gave it no console, so its `netsimd.exe` opened a visible console
  window for every emulator; now netsimd shares the emulator's hidden
  console. Other platforms still start it detached. On Windows the Dart
  VM then waits for the emulator before it exits: a command-line caller
  that should return right away ends with `exit()`.

## 1.7.0

- `AndroidDeviceService.getAndroidHome` falls back to a Homebrew
  `android-commandlinetools` SDK (`/opt/homebrew/share/...` or
  `/usr/local/share/...`) on macOS when `ANDROID_HOME` /
  `ANDROID_SDK_ROOT` are unset and `~/Library/Android/sdk` is missing.
- `AndroidDeviceService.getSimulators` / `getPhysicalDevices` throw a
  `DeviceListException` when `emulator -list-avds` or `adb devices` exits
  non-zero, times out or fails otherwise (e.g. while adb restarts). They
  used to return an empty list, which read as every device gone. When
  only the `adb devices` check for running emulators fails,
  `getSimulators` throws too instead of listing them all as shut down. An
  `emulator` or `adb` that cannot be started still lists nothing.
- `EmulatorGrpcSession.stopRecording` throws a `StateError` when the
  emulator does not confirm `screenrecord stop` (adb fails, times out or
  answers `KO`), and keeps the recording active so the caller can retry;
  it returned null and dropped the recording, although the emulator could
  still be recording. `stop()` still ends the session in that case.
- `ScrcpySession` releases its server, control socket and `adb forward`
  when the video stream ends before the session went live; only a failed
  live session gets closed by its owner.
- `ScrcpySession.stop()` cancels a video handshake still in progress
  instead of waiting for its 10 s timeout.
- A second `EmulatorGrpcSession.stopRecording()` while one is running
  waits for it and returns its result, instead of stopping, converting
  and deleting the same file again.
- `ScrcpySession.stop()` during `start()` waits (up to 3 s) until the
  start has released the `adb forward` and server process it was still
  creating, so nothing outlives `stop()`; it returned before that.

## 1.6.0

- `ScrcpySession` and `EmulatorGrpcSession` mix in `DeviceClipboard`:
  `paste` sets the device clipboard and pastes it, `copy` presses the copy
  key, `selectAll` presses Ctrl+A, and `clipboard` reports every text the device copies (scrcpy
  `SET_CLIPBOARD` / `GET_CLIPBOARD` and clipboard device messages; the
  emulator's `setClipboard` / `streamClipboard`).
- `EmulatorInput.withControl` for Ctrl shortcuts.
- `ScrcpyProtocol.text` and `setClipboard` cut text over the byte limit at
  a character boundary instead of mid UTF-8 sequence.
- `ScrcpyProtocol.setClipboard` / `copy` and `ScrcpyDeviceParser` for the
  control socket's device messages.

## 1.5.0

- `AndroidDeviceService.launchDevice` returns once the emulator is up
  instead of when it exits. It used to wait for the emulator to quit and
  held a `CommandExec` slot the whole time, so a few running emulators
  stalled every other command. The emulator now starts in its own process
  group (`ProcessStartMode.detachedWithStdio`) and outlives the caller.
- `launchDevice` throws an `EmulatorLaunchException` with the emulator's
  `FATAL` / `ERROR` output when it exits within the launch grace period
  (e.g. the AVD is already running), and when the emulator binary cannot
  be started; failures used to be ignored. `EmulatorLaunchException`
  extends `DeviceLaunchException` from `simutil_core` (now `^1.4.0`).
- `launchDevice` adds `-gpu host` on macOS for windowed launches too, not
  only headless ones: with `-gpu auto`, API 37+ AVDs render in software
  and crash shortly after boot, and switching renderers between windowed
  and headless launches invalidated the quick-boot snapshot. Launches keep
  the AVD's own `hw.gpu.mode` when it is not `auto`
  (`AndroidDeviceService.usesAutoGpu`), and the caller's `-gpu` as before.
- `AndroidDeviceService.hostGpuArgs` replaces `headlessGpuArgs`, which is
  deprecated.
- `AndroidDeviceService` takes `startProcess` (`EmulatorProcessStarter`),
  `launchGracePeriod` and `isMacOS` test seams.
- `EmulatorGrpcSession.start` keeps waiting (up to 3 min, as for an empty
  display) when the emulator answers the display check with a gRPC error
  such as `The guest has not posted new frames`, which it does while
  Android boots; the session failed at once. Errors that waiting cannot
  fix (unauthenticated, permission denied, unimplemented, invalid
  argument) still fail right away.
- `ScrcpySession` waits for `sys.boot_completed` with short `getprop`
  polls instead of one `adb shell` loop, so a booting device no longer
  holds a `CommandExec` slot for up to 3 min, and `stop()` ends the wait.
- `ScrcpySession.stop()` during `start()` no longer leaves the scrcpy
  server, its `adb shell` process or the `adb forward` behind: what the
  start creates after `stop()` is released when it returns.
- `ScrcpySession` reports `Stream ended` when the server closes the video
  socket; the worker watched `socket.done`, which only completes for the
  write side. A stream that ends while the control socket connects stays
  failed instead of turning live, and `stop()` waits for the video
  worker to exit. The video handshake gives up after 10 s in total, also
  when a connection never sends its first byte.
- `watchAndroidDevices` kills an `adb track-devices` process whose
  subscription was cancelled while it was still starting.
- `AndroidDeviceService.shutdownSimulator` and the `adb emu` calls of
  `EmulatorGrpcSession` time out after 15 s instead of waiting forever on
  a hung emulator's console. When `screenrecord stop` fails or times out,
  `EmulatorGrpcSession.stopRecording` returns null and leaves the `.webm`
  alone instead of converting a file the emulator may still be writing.
- `runFfmpeg` tries the next ffmpeg candidate only when one cannot be
  started, not again after a failed or timed-out conversion.

## 1.4.0

- `EmulatorGrpcSession` streams and controls an Android emulator over its
  gRPC API (`streamScreenshot` with the MMAP transport into a caller-owned
  RGB888 file, input through `streamInputEvent`, recording with
  `adb emu screenrecord`), like Android Studio's embedded emulator.
- `EmulatorEndpoint.find(serial)` reads an emulator's gRPC port and token
  from its discovery file (`avd/running/pid_<pid>.ini`).
- `emulatorCameraArgs(back:, front:)` builds `-camera-back` /
  `-camera-front` emulator args from `webcam<N>`, `image:<path>`,
  `video:<path>`, `virtualscene`, `emulated` or `none`; one webcam cannot
  be both cameras.
- `AndroidDeviceService.listWebcams()` lists the host cameras the emulator
  can use (`emulator -webcam-list`).
- `launchDevice(headless: true)` also adds
  `AndroidDeviceService.headlessGpuArgs` (`-gpu host`) unless the caller
  passes `-gpu`: headless emulators otherwise render in software (lavapipe)
  and stream at ~5 fps instead of ~55.
- `ScrcpySession.start` waits (up to 3 min) for `sys.boot_completed` before
  starting the server, which crashed when started on a still-booting
  emulator.

## 1.3.0

- `AndroidAutomation.install` runs `adb install -r -t` and reports the
  `Failure [...]` code. Requires `simutil_core` 1.3.0.
- `ScrcpySession` fails a live stream with `Device disconnected` when the
  server process exits (device unplugged or adb disconnected).

## 1.2.0

- `ScrcpySession.typeText(text)` / `pressKey(keycode, metaState:)` inject
  text and Android key codes over the control socket
  (`ScrcpyProtocol.text`, `ScrcpyProtocol.keycode(..., metaState:)`).
- `ScrcpySession` options `showTouches`, `stayAwake`, `turnScreenOff`
  (`ScrcpyProtocol.displayPower`) and `powerOffOnClose`.
- `AndroidDeviceService.wipeData` deletes an AVD's user data, cache and
  snapshots. Requires `simutil_core` 1.2.0.
- `ScrcpySession` adds the server's own output to the
  `scrcpy server did not start` error (e.g. a version mismatch), and waits
  up to ~10 s (was ~5 s) for a cold emulator to start the server.

## 1.1.0

- `AndroidDeviceService.adbPath` falls back to Homebrew (`/opt/homebrew/bin`,
  `/usr/local/bin`) and winget (`%LOCALAPPDATA%\Microsoft\WinGet\Links`)
  installs before bare `adb` on `PATH`.
- `ScrcpySession` reads video on a worker isolate; `attachDecoder(decode, id)`
  / `detachDecoder(id)` feed a native decoder (a C `decode` function address)
  straight from that isolate. Adds the `ffi` dependency.
- `ScrcpySession` asks the encoder for a key frame every second
  (`video_codec_options=i-frame-interval:int=1`), so a decoder that dropped
  frames recovers within a second instead of up to ~10 s.
- `ScrcpySession.press` handles `DeviceButton.volumeUp` / `volumeDown`
  (`ScrcpyProtocol.keyVolumeUp` / `keyVolumeDown`).
- `AdbWirelessPairing`: pairs Android 11+ devices over Wi-Fi and connects
  them as `ip:port` (`pairAndConnect`), including QR pairing
  (`startQr()` → `QrPairingSession.payload` / `result()`).
- `WifiDiscoveryService.watchConnectDevices()` discovers
  `_adb-tls-connect._tcp` endpoints.
- `connectDevice` / `disconnectDevice` time out after 15 s and `pairDevice`
  after 30 s (interactive priority) instead of waiting forever.
- `launchDevice(headless: true)` adds `AndroidDeviceService.headlessArgs`
  (`-no-window -no-audio -no-boot-anim`); flags the caller also passes are
  not repeated.
- `deleteSimulator` deletes an AVD (its `.ini` and data directory under
  `avdHome`).
- `watchDevices()` follows `adb track-devices` (reconnecting when the adb
  server restarts) and the AVD directory, instead of polling.
- Device listing (`adb devices`, `emu avd name`, `-list-avds`) runs at
  `CommandPriority.background`; launch and `emu kill` at `interactive`.
- `ScrcpySession`: streams and controls a device through the user's
  installed scrcpy server (`ScrcpyInstall.locate`), exposing H.264 access
  units on `video` (60 fps by default), with recording to
  `.mp4` (remuxed by ffmpeg when available, else `.ts`).
  `requestKeyFrame()` asks for a fresh key frame (at most once a second;
  requests in between are deferred, not dropped). Session setup commands
  run at `CommandPriority.interactive`.
- `AndroidAutomation.tapElement` taps a node at its own pixel center with
  `input tap` (works on permission prompts too).
- `AndroidAutomation`: relaunches apps (`am force-stop`, or `pm clear`
  with `clearState`, then `monkey`), types with `input text`
  (ASCII) and reads elements from `uiautomator dump`
  (`parseUiautomatorDump`, normalized to the `wm size` screen so dialogs
  and permission prompts map right).
- Devices carry their Android version in `platform`: emulators from the
  AVD `.ini` target, booted hardware from `ro.build.version.release`
  (`androidPlatformName` maps API levels to versions).

## 1.0.1

- Windows: resolves `adb.exe` / `emulator.exe` and defaults the SDK root to
  `%LOCALAPPDATA%\Android\Sdk`. New `isWindows` test seam on
  `AndroidDeviceService`.

## 1.0.0

- Initial release, extracted from the `simutil` app.
