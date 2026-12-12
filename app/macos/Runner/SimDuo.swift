// iPhone Duo support for SimStreamPlugin: which panel is lit, and the
// in-simulator HID bridge (`simutil-duohid`, built from SimDuoHID/) that
// carries touches to either panel and moves the hinge.

import Foundation
import IOSurface

/// One of the iPhone Duo's two screens.
enum DuoPanel: String {
  /// Cover screen on the back of the left half (`LCD`, screen 1).
  case outer
  /// Folding screen across both halves (`LCD-1`, screen 3).
  case inner

  /// Framebuffer size in pixels, native (portrait) orientation.
  var pixels: (Int, Int) {
    switch self {
    case .outer: return (1398, 2034)
    case .inner: return (2007, 2853)
    }
  }

  /// Clockwise quarter turns that show the panel upright with the device
  /// held in portrait (the helper's report then): the 3D model's screens
  /// are mapped for this.
  var portraitTurns: Int { self == .inner ? 1 : 0 }

  /// The panel whose framebuffer is [surface], by size.
  static func of(_ surface: IOSurface) -> DuoPanel? {
    let size = (IOSurfaceGetWidth(surface), IOSurfaceGetHeight(surface))
    return [.outer, .inner].first { $0.pixels == size }
  }

  static func isDuo(_ device: NSObject) -> Bool {
    guard let type = SimDuo.deviceType(device) else { return false }
    return (type.value(forKey: "identifier") as? String)?.hasSuffix(".iPhone-Duo") ?? false
  }
}

enum SimDuo {
  static func deviceType(_ device: NSObject) -> NSObject? {
    let sel = NSSelectorFromString("deviceType")
    guard device.responds(to: sel) else { return nil }
    return device.perform(sel)?.takeUnretainedValue() as? NSObject
  }

  /// Whether [surface] shows anything: SpringBoard leaves the panel it
  /// turned off black. Samples a 9x9 grid instead of reading every pixel.
  static func isLit(_ surface: IOSurface) -> Bool {
    guard IOSurfaceLock(surface, .readOnly, nil) == kIOReturnSuccess else { return false }
    defer { IOSurfaceUnlock(surface, .readOnly, nil) }
    let base = IOSurfaceGetBaseAddress(surface)
    let w = IOSurfaceGetWidth(surface), h = IOSurfaceGetHeight(surface)
    let stride = IOSurfaceGetBytesPerRow(surface)
    for gy in 1...9 {
      for gx in 1...9 {
        let p = base + (h * gy / 10) * stride + (w * gx / 10) * 4
        let px = p.load(as: UInt32.self)
        if px & 0x00F0_F0F0 != 0 { return true }
      }
    }
    return false
  }

  /// Panel coordinates (native orientation) of ([x], [y]) normalized to the
  /// upright image, which is the panel turned [quarterTurns] clockwise.
  static func panelPoint(x: Double, y: Double, quarterTurns: Int) -> (Double, Double) {
    switch quarterTurns & 3 {
    case 1: return (y, 1 - x)
    case 2: return (1 - x, 1 - y)
    case 3: return (1 - y, x)
    default: return (x, y)
    }
  }
}

/// `simutil-duohid` running inside one Duo simulator: stdin lines in,
/// `orient <panel> <degrees>` lines out (see SimDuoHID.m).
final class DuoBridge {
  private let process = Process()
  private let input = Pipe()
  private let output = Pipe()
  private let writes = DispatchQueue(label: "simutil.duo.write", qos: .userInteractive)
  private let motion = DispatchQueue(label: "simutil.duo.hinge", qos: .userInitiated)
  private let lock = NSLock()
  private var turns: [DuoPanel: Int] = [:]
  /// How the device is held, as the inner panel's turns (landscape left 0,
  /// portrait 1, landscape right 2): the inner panel's first report, then
  /// what [rotate] sent. Not the panels' later reports: folded, the inner
  /// panel is off and stops reporting, and an app's UI may not turn.
  private var held: Int?
  private var angleValue: Double?
  private var generation = 0
  private var buffered = ""
  private let startedAt = Date()

  /// Called (off the main thread) when a panel's rotation changes.
  var onRotate: (() -> Void)?
  /// Called (off the main thread) for each hinge step sent.
  var onAngle: (() -> Void)?

  init(udid: String) throws {
    guard let helper = Bundle.main.url(forResource: "simutil-duohid", withExtension: nil) else {
      throw SimStreamError("simutil-duohid is missing from the app bundle")
    }
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
    process.arguments = ["simctl", "spawn", udid, helper.path]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    output.fileHandleForReading.readabilityHandler = { [weak self] handle in
      self?.read(handle.availableData)
    }
    try process.run()
  }

  /// Clockwise quarter turns that make [panel]'s framebuffer upright.
  func quarterTurns(_ panel: DuoPanel) -> Int {
    lock.lock()
    defer { lock.unlock() }
    return turns[panel] ?? 0
  }

  /// Clockwise quarter turns of the device from portrait (1 landscape
  /// right, 3 landscape left), from how it is [held]; nil before either a
  /// turn or the inner panel's first report. The outer panel's UI can stay
  /// portrait (an iPhone app) while the device lies sideways.
  var deviceTurns: Int? {
    lock.lock()
    defer { lock.unlock() }
    return held.map { ($0 - DuoPanel.inner.portraitTurns) & 3 }
  }

  /// Whether [panel]'s rotation is known: the helper reports each panel
  /// once it starts. After 2 s without a report, unrotated is assumed.
  func knowsRotation(_ panel: DuoPanel) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return turns[panel] != nil || Date().timeIntervalSince(startedAt) > 2
  }

  /// Last angle sent, nil before the first [hinge].
  var angle: Double? {
    lock.lock()
    defer { lock.unlock() }
    return angleValue
  }

  private func read(_ data: Data) {
    guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
    buffered += text
    while let newline = buffered.firstIndex(of: "\n") {
      let words = buffered[..<newline].split(separator: " ")
      buffered.removeSubrange(...newline)
      if words.count == 3, words[0] == "orient", let panel = DuoPanel(rawValue: String(words[1])),
        let degrees = Int(words[2])
      {
        lock.lock()
        let changed = turns[panel] != degrees / 90
        turns[panel] = degrees / 90
        // Only the start: an app's own UI turn is not the device's.
        if panel == .inner, held == nil { held = degrees / 90 }
        lock.unlock()
        if changed { onRotate?() }
      }
    }
  }

  private func send(_ line: String) {
    writes.async { [input] in
      try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    }
  }

  /// Turns the device a quarter turn from how it is [held]. A Duo has no
  /// upside down, so the turn past either landscape throws.
  func rotate(right: Bool) throws {
    let names = ["landscape-left", "portrait", "landscape-right"]
    lock.lock()
    let next = (held ?? DuoPanel.inner.portraitTurns) + (right ? 1 : -1)
    let valid = names.indices.contains(next)
    if valid { held = next }
    lock.unlock()
    guard valid else { throw SimStreamError("An iPhone Duo cannot turn upside down") }
    send("orientation \(names[next])")
    onRotate?()
  }

  func touch(_ panel: DuoPanel, phase: String, x: Double, y: Double) {
    send(String(format: "touch %@ %@ %.5f %.5f", panel.rawValue, phase, x, y))
  }

  /// Moves the hinge to [target] degrees from [start] (the current angle
  /// when known). SpringBoard ignores a jump, so it sweeps 5° every 15 ms;
  /// a newer call takes over a sweep still running.
  func hinge(to target: Double, from start: Double) {
    lock.lock()
    generation += 1
    let mine = generation
    let from = angleValue ?? start
    lock.unlock()
    let target = min(180, max(0, target))
    motion.async { [self] in
      let steps = max(1, Int((abs(target - from) / 5).rounded(.up)))
      for i in 1...steps {
        lock.lock()
        let current = generation == mine
        if current { angleValue = from + (target - from) * Double(i) / Double(steps) }
        let value = angleValue ?? target
        lock.unlock()
        guard current else { return }
        send(String(format: "hinge %.1f", value))
        onAngle?()
        Thread.sleep(forTimeInterval: 0.015)
      }
    }
  }

  func stop() {
    output.fileHandleForReading.readabilityHandler = nil
    try? input.fileHandleForWriting.close()
    if process.isRunning { process.terminate() }
  }
}
