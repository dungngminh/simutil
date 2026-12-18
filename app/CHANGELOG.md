# Changelog

All notable changes to the SimUtil desktop app will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Fixed

- Starting a Maestro flow while another runs no longer hides the running
  one in the Scenarios panel (with its Stop button).
- Maestro flows run on Windows: SimUtil finds Maestro there and stops it
  completely.
- Quitting SimUtil stops a Maestro flow that is still running.

## [0.8.0] - 2026-12-18

### Added

- Dark mode switch in a running device's context menu, for Android
  emulators and phones and iOS simulators.

### Changed

- Scenarios now run [Maestro](https://maestro.dev) flows instead of the
  built-in step format: pick which streamed devices to run on (or all of them)
  and the same flow runs on them at once, in parallel. A Samples menu loads
  ready-made example flows for Android and iOS, and the starting flow
  matches the devices you stream. While a flow runs, each step shows beside
  its line whether it is running, passed or failed (hover a failure for the
  reason, per device). The devices list (a button above the editor) picks
  where to run, shows each device's step progress, and opens one device's
  log and steps; the eraser button clears past results. Flows an agent runs
  show in the editor too. Needs the Maestro CLI installed.

### Fixed

- On macOS, Android emulators now show up when the Android SDK is
  installed with Homebrew (`android-commandlinetools`) and SimUtil is
  opened from Finder or the Dock.
- When an Android emulator does not confirm that a recording stopped, the
  recording stays active and shows the error, so stopping it again
  retries instead of starting a new recording.
- Closing an Android stream or quitting SimUtil while the stream is still
  starting no longer leaves adb running.
- Closing an Android emulator's stream while its recording is being
  stopped no longer converts the recording twice.
- Quitting SimUtil on macOS with Cmd+Q, the menu or the Dock now stops
  its streams, recordings and helper processes, like closing the window
  does; before, adb kept running in the background.
- Quitting SimUtil while an iOS simulator's recording is still starting
  no longer leaves the recording running, and closing its stream then
  stops the recording right away.
- A right or middle click on a stream no longer taps the device, and taps
  on the iPhone's Dynamic Island reach the simulator.
- Characters typed with Option (macOS) or AltGr (Windows), such as `@` on
  a German keyboard, reach the device.
- An Android device's stream on macOS (over USB or Wi-Fi) recovers after
  a decoding error (for example after the Mac wakes from sleep) instead of
  freezing until the phone sends a full frame on its own.
- Choosing Slim twice while the simulator reboots no longer reboots it a
  second time.
- A stream tile no longer stays lifted when its stream closes while it is
  being dragged.
- When a device cannot open in its own window, the error is shown.
- Tapping an iOS simulator element by label through MCP presses the
  element that was found, even when several share the same label, instead
  of the first of them.
- Clicking stop again while a device recording is still saving no longer
  starts a new, hidden recording.
- Closing a device tile (or shutting the device down) while it records
  saves the video and shows it like any other recording.
- A double click on the grid recording button starts one recording, not
  two.
- Closing an iOS simulator tile while its stream is still connecting no
  longer leaves the simulator's capture running in the background.
- Windows: recordings and screenshots of Android devices connected over
  Wi-Fi are saved again (their name contained a `:`), and "Show in
  Explorer" selects the file.
- A settings file SimUtil cannot read (for example after editing it by
  hand) is kept as `desktop-settings.json.bak` instead of being replaced
  by the next change, which kept only that one setting.

## [0.7.1] - 2026-12-13

### Fixed

- Much lower CPU use while streaming. Closed notifications no longer keep
  animating out of sight while another one stays open, which kept the
  whole window redrawing at full refresh rate. iOS simulator frames are
  now copied on the GPU, halving the CPU cost of each moving simulator
  screen.
- Lower memory use while streaming iOS simulators: each simulator is
  streamed at the size it takes on screen, so a small grid tile no longer
  keeps full-resolution frames.
- Lower CPU and memory use overall: the window draws in standard color
  instead of wide color (half the memory per window), Android emulator
  frames are converted on the GPU, moving iOS simulators cost less CPU, and
  the iPhone Duo 3D view needs about 50 MB less.

## [0.7.0] - 2026-12-13

### Added

- iPhone Duo simulators (macOS): a hinge bar under the stream folds the
  device (closed, half open, open, or any angle in between), and touches
  reach both the inner and the outer screen. With the device frame on, the
  Duo is shown in 3D, folding with the hinge, with its live screen on it;
  click a screen to touch it. Agents can fold it too (`sim_fold`). It
  rotates between portrait and either landscape (it has no upside down),
  and the 3D view keeps its turn while you fold it.
- Apple Watch simulators show in a device frame, and iPhone simulators in
  a frame of the real phone's colours; pick the frame colour (finish, band)
  per device from its menu, among that model's own colours. The side
  buttons still click.
- Clipboard in streams: with a stream focused, Cmd+V (Ctrl+V on Windows and
  Linux) pastes your computer's clipboard into the device, Cmd+A selects
  all text in the focused field, and Cmd+C copies the device's selection to
  your computer. Text copied on an Android device
  or emulator lands on your computer's clipboard right away.
- Rotate an iOS simulator, Android emulator or Android device left or
  right from the buttons on its stream. Apps that support the new
  orientation turn, and the stream turns with them; touches still land
  where you click. Agents can rotate a device too.

### Fixed

- The MCP server answers a request with a wrongly typed field (for
  example `arguments` that is not an object) with an error instead of
  never replying, so the agent no longer hangs.
- A single slow or failed device lookup (for example a hung `simctl`) no
  longer empties the device list and closes the open streams of that
  platform after 15 seconds.
- Starting or shutting down a device shows a spinner until it has really
  started or stopped. An Android emulator used to show Start again while
  it was still booting, or Shut down for several seconds after stopping,
  and sometimes kept the wrong state for up to a minute.

## [0.6.1] - 2026-11-21

### Fixed

- The iOS device list no longer freezes when Xcode's simulator service
  hangs (for example after an Xcode update).
- Starting a device recording that fails (for example an iOS simulator
  that cannot write the file) shows the error instead of nothing, and a
  failed recording is no longer reported as saved.
- An iOS simulator that fails to start shows its error instead of
  starting silently.
- Running several Android emulators no longer stalls SimUtil: each one
  used to block a slot for device commands until it was shut down.
- An Android emulator that fails to start (for example because it is
  already running) shows its error.
- Android emulators started with a window use your Mac's GPU, like
  headless ones: emulators with API 37 or newer no longer crash shortly
  after starting, and switching between window and headless no longer
  forces a slow cold boot. A GPU mode set in Android Studio is kept.
- Streaming an Android emulator right after starting it no longer fails
  with "The guest has not posted new frames"; the stream waits until the
  emulator shows its first frame.
- Closing the stream of an Android device that is still booting no longer
  leaves the streaming server running on it.
- A stream shows that it ended when the device stops sending video,
  instead of freezing on the last frame.
- Shutting down or recording a frozen Android emulator no longer hangs.
- A failed video conversion after a recording is no longer run a second
  time.

## [0.6.0] - 2026-11-11

### Added

- Open a stream in its own window: the window button on a stream's header
  moves that device out of the grid into a separate, resizable window.
  Streaming the device again brings its window to the front; "Back to the
  main window" returns it to the grid, and closing the window ends the
  stream. Closing the main window while device windows are open only hides
  it (the Dock icon brings it back); SimUtil quits once the last device
  window closes. If a window cannot open, the stream stays in the grid and
  SimUtil says why.

### Changed

- A stream's title wraps to two lines before it is cut.
- Settings changed in a device window last until it closes.

## [0.5.0] - 2026-10-23

### Added

- Pick what an Android emulator's back and front cameras see: your Mac's
  webcam, an image or a video file. Set it from the device menu (Camera,
  used from the next start) or the camera button on a running emulator's
  stream (restarts it). SimUtil asks for Camera access before an emulator
  uses your webcam. Agents can set it over MCP too.
- Give iOS simulator apps a camera (macOS): pick your Mac's webcam, an
  image or a looping video from the device menu (Camera) or the camera
  button on its stream, then open an app with it; switching the source
  updates running apps live, and closing its stream or shutting it down
  turns the camera off. Agents can pass
  a camera to launch_app over MCP. Uses serve-sim's camera injector.

### Changed

- Connected iPhones and iPads show up faster, and their device frame loads
  without waiting on `devicectl`.
- Android emulators stream straight from the emulator on macOS, like
  Android Studio's embedded emulator: a steady 60 fps with less load on
  the emulator, sized to the view. Older emulators, ones started without
  gRPC, and other platforms keep using scrcpy. Emulator recordings are
  made by the emulator itself.

### Fixed

- Android emulators started for streaming (headless) use your computer's
  GPU: their stream runs at full speed instead of a few frames a second.
- Streaming an Android emulator right as it starts no longer fails with
  "scrcpy server did not start"; the stream waits for Android to finish
  booting.

## [0.4.0]

### Added

- Update SimUtil from inside the app: on launch a toast tells you when a
  newer version is out, and "Update & restart" installs it the way you
  installed SimUtil (Homebrew, DMG, Windows installer or AppImage), no
  reinstall needed, with download and install progress, and a toast once
  the new version starts. Missed it? Click the arrow next to the SimUtil
  title.
- The app remembers your settings between launches: stream layout,
  headless mode, grid recording quality, Slim mode, and each device's
  stream options (frame, scrcpy resolution, frame rate, bit rate, touches,
  stay awake, screen off).

### Changed

- Pump `simutil_apple` to 1.3.1 for supporting iOS real devices discovery in later macOS 27 and older than macOS 27

### Fixed

- Streaming an iPhone connected only over Wi-Fi no longer shows another
  iPhone's screen. Wi-Fi streaming is not supported yet; connect it by USB
  cable.
- Wiping or deleting a simulator / emulator shows a loading toast that turns
  into a success or error toast, instead of a red toast on success.

## [0.3.0] - 2026-10-14

### Added

- Install apps by dropping them on a device: drag an `.apk` onto an Android
  stream or device row, or an `.app` / `.ipa` onto an iOS one.
- `install_app` MCP tool installs an app file on a device.
- Dropping an iPhone build on a simulator offers to convert it so it runs
  there (Apple Silicon Macs, apps not downloaded from the App Store); the
  `install_app` MCP tool does the same with `convert_for_simulator`.
- Stream an iPhone or iPad connected by USB cable (view only, on macOS),
  with its device frame, screenshots and recording with sound.

### Changed

- Real devices are listed before emulators and simulators.
- Unplugging or disconnecting a streamed device closes its stream right
  away, saving a running recording.

### Fixed

- iPhones and iPads connected by cable no longer go missing from the device
  list until Xcode connects to them.

## [0.2.0] - 2026-10-13

### Added

- Screenshot button on each stream and for the whole grid; images are saved
  next to recordings.
- Type on a device from your keyboard: turn on the keyboard button of a
  stream and keys, including arrows, Enter and Backspace, go to it; using
  another device turns it off.
- Reorder the grid by dragging: long-press a stream's title bar and it
  follows the pointer while the other streams slide out of the way.
- More scrcpy options in an Android device's context menu (under "scrcpy
  options"): show touches, stay awake, turn the device screen off while
  streaming, screen off when the stream closes.
- Console Log panel: tap the logo five times to see MCP calls, running shell
  commands and app state changes as they happen.
- A stream that disconnects closes its tile (a running recording is saved
  first); a stream that fails to start still shows why.
- Wipe data for a shut-down emulator or simulator, right in its context
  menu next to Delete (no submenu any more).

### Fixed

- Top bar buttons respond right away instead of after a short delay.
- "scrcpy server did not start" now says why the server failed, and a slow
  emulator gets more time to start it.

## [0.1.0] - 2026-10-12

First version of the desktop app (macOS, Windows, Linux).

### Added

- Stream and control many Android emulators / devices and iOS simulators side
  by side, in a grid or spotlight layout, with touch, swipe and navigation
  buttons on every stream.
- The device list shows each device's iOS or Android version; its state
  shows as the dot on the icon.
- Start devices headless; launch an Android emulator with Cold Boot, No
  Audio or both from its context menu.
- Slim mode for iOS simulators: background services off, about 1 GB of memory
  each instead of 4 GB.
- Connect Android devices over Wi-Fi with a QR code, a pairing code or an IP.
- Record one device or the whole grid. On macOS grid recording is native,
  smooth and color-accurate, with a 60 fps "Smooth" preset.
- Recording time (`REC 00:01:23`) on the recording device and next to the
  grid's stop button.
- MCP server so agents can list, start, stream, tap, swipe, screenshot and
  record devices.
- MCP scenarios run on many devices at once, starting together. iOS
  simulators switch to Slim mode first, with a notice.
- MCP device list shows each stream's frames per second.
- Stop a running scenario from the studio's Stop button or the MCP
  `stop_scenario` tool.
- Scenario launches restart the app fresh; `clear_state: true` also wipes
  its data first.
- Taps by label press the element natively (Android `input tap` at its
  pixels, iOS simulators through accessibility), falling back to a touch.
- MCP can launch apps, type text and tap elements by their accessibility
  label, so one scenario works across screen sizes; scenario steps can
  repeat. A dot on the stream shows where an agent taps or swipes.
- With many streams the grid keeps tiles at a usable size and scrolls,
  instead of shrinking every stream to a sliver.
- Scenario studio beside the streams: write a scenario in YAML (or open a
  .yaml file), run it, and watch each step's status next to its line; a
  failed step shows its error. Scenarios agents run show there too.
- Scenario steps can run only when an element is (or is not) on screen
  (`if_visible`, `if_not_visible`; skipped steps show as skipped), and
  `assert_visible` / `assert_not_visible` check the screen.
- The scenario editor colors the YAML and suggests actions, options,
  buttons and device names as you type.
- MCP swipes can start on an element and repeat until another shows up, to
  scroll lists and pickers to a value.
- Installers: a DMG for macOS (also `brew install --cask`), a setup `.exe`
  for Windows (also `winget`), and an AppImage for Linux (also a one-line
  install script). Each also installs adb and FFmpeg.
- Android streaming works without installing scrcpy: the app brings its own
  scrcpy server.

### Changed

- Android streams recover within a second after dropping frames. On macOS
  they also decode off the UI thread, so many streams stay smooth while the
  app is busy.
- Shorter Slim mode texts in the toolbar, menus and toasts.

### Fixed

- iPhone Air shows its own device frame instead of a stretched Pro Max one.
