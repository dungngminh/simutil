// Live iOS Simulator screens as Flutter textures, plus touch/button input.
//
// Adapted from serve-sim (https://github.com/EvanBacon/serve-sim),
// Copyright Evan Bacon, Apache License 2.0: FrameCapture.swift,
// HIDInjector.swift, SimFrameworks.swift, PixelBufferUtils.swift and
// FramebufferSurfaceSelector.swift, trimmed to capture + touch + buttons.

import Accelerate
import Cocoa
import CoreVideo
import FlutterMacOS
import IOSurface
import Metal
import MetalPerformanceShaders

// MARK: - Private frameworks

enum SimFrameworks {
  static let developerDir: String = {
    let fallback = "/Applications/Xcode.app/Contents/Developer"
    let pipe = Pipe()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
    process.arguments = ["-p"]
    process.standardOutput = pipe
    guard (try? process.run()) != nil else { return fallback }
    process.waitUntilExit()
    let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (out?.isEmpty ?? true) ? fallback : out!
  }()

  static let load: Void = {
    let dev = developerDir
    for path in [
      "/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
      "\(dev)/Library/PrivateFrameworks/CoreSimulator.framework/CoreSimulator",
      "\(dev)/../SharedFrameworks/SimulatorKit.framework/SimulatorKit",  // Xcode 27+
      "\(dev)/Library/PrivateFrameworks/SimulatorKit.framework/SimulatorKit",  // Xcode 26-
    ] {
      _ = dlopen(path, RTLD_NOW)
    }
  }()

  static func device(udid: String) -> NSObject? {
    _ = load
    guard let contextClass = NSClassFromString("SimServiceContext") as? NSObject.Type,
      let context = contextClass.perform(
        NSSelectorFromString("sharedServiceContextForDeveloperDir:error:"),
        with: developerDir, with: nil)?.takeUnretainedValue() as? NSObject,
      let deviceSet = context.perform(
        NSSelectorFromString("defaultDeviceSetWithError:"), with: nil)?
        .takeUnretainedValue() as? NSObject,
      let devices = deviceSet.value(forKey: "devices") as? [NSObject]
    else { return nil }
    return devices.first { ($0.value(forKey: "UDID") as? NSUUID)?.uuidString == udid }
  }

  /// The simulator device type (`SimDeviceType`) of the hardware model
  /// [model] (`iPhone15,2`), matched on its profile's `modelIdentifier`.
  static func deviceType(model: String) -> NSObject? {
    _ = load
    guard let contextClass = NSClassFromString("SimServiceContext") as? NSObject.Type,
      let context = contextClass.perform(
        NSSelectorFromString("sharedServiceContextForDeveloperDir:error:"),
        with: developerDir, with: nil)?.takeUnretainedValue() as? NSObject,
      let types = context.value(forKey: "supportedDeviceTypes") as? [NSObject]
    else { return nil }
    return types.first { type in
      guard let bundle = type.value(forKey: "bundlePath") as? String,
        let profile = NSDictionary(
          contentsOfFile: "\(bundle)/Contents/Resources/profile.plist")
      else { return false }
      return profile["modelIdentifier"] as? String == model
    }
  }

  static func deviceType(of device: NSObject) -> NSObject? {
    let typeSel = NSSelectorFromString("deviceType")
    guard device.responds(to: typeSel) else { return nil }
    return device.perform(typeSel)?.takeUnretainedValue() as? NSObject
  }

  /// Native screen size in pixels from the private `SimDeviceType.mainScreenSize`.
  static func mainScreenSize(_ device: NSObject) -> CGSize? {
    deviceType(of: device).flatMap(mainScreenSize(type:))
  }

  static func mainScreenSize(type: NSObject) -> CGSize? {
    let sizeSel = NSSelectorFromString("mainScreenSize")
    guard type.responds(to: sizeSel) else { return nil }
    typealias GetSize = @convention(c) (AnyObject, Selector) -> CGSize
    let size = unsafeBitCast(type.method(for: sizeSel), to: GetSize.self)(type, sizeSel)
    return size.width > 0 && size.height > 0 ? size : nil
  }

  /// UI orientation of a framebuffer display descriptor, from its
  /// `screenProperties` (Xcode 26+): 1 portrait, 2 upside down, 3 landscape
  /// left, 4 landscape right. Nil on older CoreSimulator, and for a screen
  /// that is not built in (TVOut, CarPlay, Device Hub's presentation screen).
  static func uiOrientation(_ descriptor: NSObject) -> UInt32? {
    let propsSel = NSSelectorFromString("screenProperties")
    guard descriptor.responds(to: propsSel),
      let props = descriptor.perform(propsSel)?.takeUnretainedValue() as? NSObject,
      uint32(props, "screenType") == 0
    else { return nil }
    return uint32(props, "uiOrientation")
  }

  private static func uint32(_ object: NSObject, _ name: String) -> UInt32? {
    let sel = NSSelectorFromString(name)
    guard object.responds(to: sel) else { return nil }
    typealias Get = @convention(c) (AnyObject, Selector) -> UInt32
    return unsafeBitCast(object.method(for: sel), to: Get.self)(object, sel)
  }
}

@objc private protocol FramebufferDescriptor {
  @objc(registerScreenCallbacksWithUUID:callbackQueue:frameCallback:surfacesChangedCallback:propertiesChangedCallback:)
  func registerScreenCallbacks(
    uuid: UUID,
    callbackQueue: DispatchQueue,
    frameCallback: @convention(block) @escaping () -> Void,
    surfacesChangedCallback: @convention(block) @escaping () -> Void,
    propertiesChangedCallback: @convention(block) @escaping () -> Void
  )
}

// MARK: - Capture

/// Captures one simulator's framebuffer into a Flutter texture.
final class SimCapture: NSObject, FlutterTexture {
  private let queue = DispatchQueue(label: "simutil.sim-capture", qos: .userInteractive)
  private let lock = NSLock()
  private var latest: CVPixelBuffer?
  private var pool: CVPixelBufferPool?
  private var poolSize = (0, 0)
  private var descriptors: [(NSObject, UUID)] = []
  /// Surface id, seed and rotation of the last frame copied.
  private var lastFrame: (UInt32, UInt32, Int)?
  private var expectedSize: CGSize?
  private var io: NSObject?
  private var rewireTimer: DispatchSourceTimer?
  private var frames = 0
  /// Under `lock`: a captured frame Flutter has not pulled yet, and how many
  /// frames it pulled.
  private var fresh = false
  private var shown = 0

  var framesShown: Int {
    lock.lock()
    defer { lock.unlock() }
    return shown
  }

  var onFrame: (() -> Void)?
  var onSize: ((Int, Int) -> Void)?
  /// The UI orientation changed (see `SimFrameworks.uiOrientation`). The
  /// framebuffer stays portrait: a landscape app draws into it sideways.
  var onOrientation: ((UInt32) -> Void)?
  private var lastOrientation: UInt32?
  /// A second frame listener (the iPhone Duo 3D view); set with
  /// [setOnFrame3D].
  private var onFrame3D: (() -> Void)?

  func setOnFrame3D(_ callback: (() -> Void)?) {
    queue.async {
      self.onFrame3D = callback
      // The panel turn depends on it (see capture).
      self.capture()
    }
  }

  /// An iPhone Duo turned: clockwise quarter turns of the device from
  /// portrait (see [DuoBridge.deviceTurns]).
  var onDuoTurns: ((Int) -> Void)?
  private var lastDuoTurns: Int?

  /// Set before [start] for an iPhone Duo: the capture then follows the lit
  /// panel and turns it upright.
  var duo: DuoBridge?
  private var panelValue: DuoPanel?
  /// Panels whose surface changed last, newest first (capture queue).
  private var recent: [DuoPanel] = []
  private var seeds: [UInt32: UInt32] = [:]

  /// The Duo panel shown and its clockwise quarter turns.
  var shownPanel: (DuoPanel, Int)? {
    lock.lock()
    defer { lock.unlock() }
    return panelValue.map { ($0, duo?.quarterTurns($0) ?? 0) }
  }

  /// Pixel size of the screen (after rotation); frames may be smaller,
  /// scaled to [setViewSize].
  var size: (Int, Int)? {
    lock.lock()
    defer { lock.unlock() }
    return fullSize
  }
  /// Under `lock`.
  private var fullSize: (Int, Int)?

  /// Capture queue: the largest frame the view shows, in pixels.
  private var viewSize: (Int, Int)?

  /// Scales later frames to fit `width` x `height` pixels (never up): a
  /// grid tile needs a fraction of the screen's pixels, and each frame in
  /// flight is a buffer of that size.
  func setViewSize(_ width: Int, _ height: Int) {
    queue.async { [self] in
      let size = width > 0 && height > 0 ? (width, height) : nil
      if size?.0 == viewSize?.0 && size?.1 == viewSize?.1 { return }
      viewSize = size
      lastFrame = nil
      capture()
    }
  }

  func start(device: NSObject) throws {
    expectedSize = SimFrameworks.mainScreenSize(device)
    guard let io = device.perform(NSSelectorFromString("io"))?.takeUnretainedValue() as? NSObject
    else { throw SimStreamError("Simulator IO is unavailable") }
    self.io = io
    duo?.onRotate = { [weak self] in
      self?.queue.async { self?.capture() }
    }
    if duo != nil {
      // In case the helper never reports a rotation (see knowsRotation).
      queue.asyncAfter(deadline: .now() + 2.1) { [weak self] in self?.capture() }
    }
    try queue.sync { try wire() }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + 1, repeating: 1)
    timer.setEventHandler { [weak self] in
      guard let self, self.frames == 0 else { return }
      try? self.wire()
    }
    timer.resume()
    rewireTimer = timer
  }

  private func wire() throws {
    guard let io else { return }
    io.perform(NSSelectorFromString("updateIOPorts"))
    unregister()
    guard let ports = io.value(forKey: "deviceIOPorts") as? [NSObject] else {
      throw SimStreamError("Simulator has no IO ports")
    }
    let surfSel = NSSelectorFromString("framebufferSurface")
    for port in ports {
      guard let id = port.perform(NSSelectorFromString("portIdentifier"))?.takeUnretainedValue(),
        "\(id)" == "com.apple.framebuffer.display",
        let desc = port.perform(NSSelectorFromString("descriptor"))?.takeUnretainedValue()
          as? NSObject,
        desc.responds(to: surfSel),
        desc.responds(to: #selector(FramebufferDescriptor.registerScreenCallbacks))
      else { continue }
      let uuid = UUID()
      unsafeBitCast(desc, to: FramebufferDescriptor.self).registerScreenCallbacks(
        uuid: uuid, callbackQueue: queue,
        frameCallback: { [weak self] in self?.capture() },
        surfacesChangedCallback: { [weak self] in
          self?.surfaces = nil
          self?.capture()
        },
        propertiesChangedCallback: { [weak self] in self?.orientationChanged() })
      descriptors.append((desc, uuid))
    }
    if descriptors.isEmpty {
      throw SimStreamError("No simulator display found (is the Simulator window connected?)")
    }
    orientationChanged()
    capture()
  }

  private func orientationChanged() {
    // A Duo reports its turns per panel (onDuoTurns).
    guard duo == nil, let value = descriptors.lazy.compactMap({ SimFrameworks.uiOrientation($0.0) }).first,
      value != lastOrientation
    else { return }
    lastOrientation = value
    onOrientation?(value)
  }

  private func unregister() {
    let sel = NSSelectorFromString("unregisterScreenCallbacksWithUUID:")
    for (desc, uuid) in descriptors where desc.responds(to: sel) {
      desc.perform(sel, with: uuid)
    }
    descriptors.removeAll()
    surfaces = nil
  }

  /// The device's own display; Xcode 27 Device Hub may also publish a large
  /// presentation surface, so match the native size before falling back to
  /// the largest live surface.
  /// The displays' surfaces, read again when the simulator says they
  /// changed: each read is a synchronous XPC call per display, which cost
  /// more than the frame copy when done per frame. A new frame shows in the
  /// surface's seed.
  private var surfaces: [IOSurface]?

  private func currentSurface() -> IOSurface? {
    let surfaces = self.surfaces ?? readSurfaces()
    self.surfaces = surfaces.isEmpty ? nil : surfaces
    if duo != nil { return duoSurface(surfaces) }
    if let expected = expectedSize {
      let w = Int(expected.width.rounded()), h = Int(expected.height.rounded())
      if let match = surfaces.first(where: {
        let sw = IOSurfaceGetWidth($0), sh = IOSurfaceGetHeight($0)
        return (sw == w && sh == h) || (sw == h && sh == w)
      }) {
        return match
      }
    }
    return surfaces.max { IOSurfaceGetWidth($0) * IOSurfaceGetHeight($0) < IOSurfaceGetWidth($1) * IOSurfaceGetHeight($1) }
  }

  private func readSurfaces() -> [IOSurface] {
    let surfSel = NSSelectorFromString("framebufferSurface")
    return descriptors.compactMap { desc, _ in
      guard let obj = desc.perform(surfSel)?.takeUnretainedValue() else { return nil }
      return unsafeBitCast(obj, to: IOSurface.self)
    }.filter { IOSurfaceGetWidth($0) > 0 && IOSurfaceGetHeight($0) > 0 }
  }

  /// The lit Duo panel; when both look lit (or dark), the one that changed
  /// last, then the one already shown.
  private func duoSurface(_ surfaces: [IOSurface]) -> IOSurface? {
    var panels: [DuoPanel: IOSurface] = [:]
    for surface in surfaces {
      guard let panel = DuoPanel.of(surface) else { continue }
      panels[panel] = surface
      let id = IOSurfaceGetID(surface), seed = IOSurfaceGetSeed(surface)
      if seeds[id] != seed {
        seeds[id] = seed
        recent.removeAll { $0 == panel }
        recent.insert(panel, at: 0)
      }
    }
    let lit = panels.filter { SimDuo.isLit($0.value) }.keys
    lock.lock()
    let shown = panelValue
    lock.unlock()
    let order = recent + [shown, .outer].compactMap { $0 }
    let panel =
      lit.count == 1 ? lit.first! : order.first { panels[$0] != nil && (lit.isEmpty || lit.contains($0)) }
    guard let panel else { return nil }
    lock.lock()
    panelValue = panel
    lock.unlock()
    return panels[panel]
  }

  private func capture() {
    guard let surface = currentSurface() else { return }
    // A Duo panel drawn before its rotation is known would show sideways
    // in the wrong frame for a moment.
    if let duo, let panel = shownPanel?.0, !duo.knowsRotation(panel) { return }
    var turns = shownPanel?.1 ?? 0
    if let (panel, panelTurns) = shownPanel {
      // The device's turn, not the lit panel's: folding onto a panel whose
      // UI stays portrait would otherwise flip the 3D view on the hinge.
      let relative = duo?.deviceTurns ?? (panelTurns - panel.portraitTurns) & 3
      if relative != lastDuoTurns {
        lastDuoTurns = relative
        onDuoTurns?(relative)
      }
      // The 3D model's screen shows the panel as held in portrait; the
      // view around it turns instead.
      if onFrame3D != nil { turns = panel.portraitTurns }
    }
    let (sw, sh) = (IOSurfaceGetWidth(surface), IOSurfaceGetHeight(surface))
    let size = turns & 1 == 1 ? (sh, sw) : (sw, sh)
    // Until the view tells its size a frame would be full size, and the
    // buffers it leaves behind outlive the pool. The size still goes out:
    // without a known screen size it is what shows the view, which then
    // tells its size, and setViewSize captures again.
    if duo == nil && viewSize == nil {
      report(size)
      return
    }
    let key = (IOSurfaceGetID(surface), IOSurfaceGetSeed(surface), turns)
    if let lastFrame, lastFrame == key { return }

    var wrapped: Unmanaged<CVPixelBuffer>?
    guard CVPixelBufferCreateWithIOSurface(kCFAllocatorDefault, surface, nil, &wrapped)
      == kCVReturnSuccess, let source = wrapped?.takeRetainedValue(),
      let copy = copyBuffer(source, quarterTurns: turns)
    else { return }
    // Only a copied frame counts as seen: a failed copy is tried again on
    // the next callback rather than leaving a still screen blank.
    lastFrame = key

    lock.lock()
    latest = copy
    fresh = true
    lock.unlock()
    frames += 1
    report(size)
    onFrame?()
    onFrame3D?()
  }

  /// Sends [size], the screen's size after rotation, when it changed.
  private func report(_ size: (Int, Int)) {
    lock.lock()
    let changed = fullSize.map { $0 != size } ?? true
    fullSize = size
    lock.unlock()
    if changed { onSize?(size.0, size.1) }
  }

  /// The source surface is recycled by the simulator, so deep-copy it into
  /// a pooled BGRA buffer Flutter can hold on to.
  private func copyBuffer(_ source: CVPixelBuffer, quarterTurns: Int = 0) -> CVPixelBuffer? {
    let sw = CVPixelBufferGetWidth(source), sh = CVPixelBufferGetHeight(source)
    var (w, h) = quarterTurns & 1 == 1 ? (sh, sw) : (sw, sh)
    // A Duo's 3D view draws the frame at its own size, and a turned frame
    // is copied on the CPU, as is every frame without Metal: those stay full
    // size.
    let scaled = quarterTurns & 3 == 0 && duo == nil && scaler != nil && Self.blitQueue != nil
      && !gpuFailed
      && CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA
    if scaled, let (vw, vh) = viewSize {
      let s = min(Double(vw) / Double(w), Double(vh) / Double(h), 1)
      (w, h) = (max(1, Int((Double(w) * s).rounded())), max(1, Int((Double(h) * s).rounded())))
    }
    if pool == nil || poolSize != (w, h) {
      let attrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: w,
        kCVPixelBufferHeightKey as String: h,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        kCVPixelBufferMetalCompatibilityKey as String: true,
      ]
      CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
      poolSize = (w, h)
      // Let the old pool's buffers go.
      textures.removeAll()
    }
    var out: CVPixelBuffer?
    guard let pool, CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &out)
      == kCVReturnSuccess, let dst = out
    else { return nil }
    if quarterTurns & 3 == 0, gpuCopy(source, to: dst) { return dst }
    // The CPU copy below cannot scale: copy this and later frames full size.
    if scaled && (w, h) != (sw, sh) {
      gpuFailed = true
      return copyBuffer(source, quarterTurns: quarterTurns)
    }
    CVPixelBufferLockBaseAddress(source, .readOnly)
    CVPixelBufferLockBaseAddress(dst, [])
    defer {
      CVPixelBufferUnlockBaseAddress(dst, [])
      CVPixelBufferUnlockBaseAddress(source, .readOnly)
    }
    guard let src = CVPixelBufferGetBaseAddress(source),
      let dstAddr = CVPixelBufferGetBaseAddress(dst)
    else { return nil }
    let srcStride = CVPixelBufferGetBytesPerRow(source)
    let dstStride = CVPixelBufferGetBytesPerRow(dst)
    if quarterTurns & 3 != 0 {
      var from = vImage_Buffer(
        data: src, height: vImagePixelCount(sh), width: vImagePixelCount(sw), rowBytes: srcStride)
      var to = vImage_Buffer(
        data: dstAddr, height: vImagePixelCount(h), width: vImagePixelCount(w), rowBytes: dstStride)
      // vImage counts counter-clockwise turns.
      var black: [UInt8] = [0, 0, 0, 255]
      let ccw = UInt8((4 - quarterTurns & 3) & 3)
      guard vImageRotate90_ARGB8888(&from, &to, ccw, &black, vImage_Flags(kvImageNoFlags)) == kvImageNoError
      else { return nil }
    } else if srcStride == dstStride {
      memcpy(dstAddr, src, srcStride * h)
    } else {
      let rowBytes = min(srcStride, dstStride)
      for row in 0..<h {
        memcpy(dstAddr + row * dstStride, src + row * srcStride, rowBytes)
      }
    }
    return dst
  }

  private static let gpu = MTLCreateSystemDefaultDevice()
  private static let blitQueue = gpu?.makeCommandQueue()
  /// A scaled GPU copy failed: frames are copied full size from then on.
  private var gpuFailed = false
  private lazy var scaler = Self.gpu.map { MPSImageBilinearScale(device: $0) }

  /// Copies a BGRA frame on the GPU, scaled to `dst`'s size: a
  /// full-resolution `memcpy` per frame costs a CPU core's worth of memory
  /// bandwidth at 60 fps. False when the frame is not plain BGRA or Metal is
  /// unavailable; the caller then copies on the CPU.
  private func gpuCopy(_ source: CVPixelBuffer, to dst: CVPixelBuffer) -> Bool {
    guard let device = Self.gpu, let queue = Self.blitQueue,
      CVPixelBufferGetPixelFormatType(source) == kCVPixelFormatType_32BGRA,
      let from = CVPixelBufferGetIOSurface(source)?.takeUnretainedValue(),
      let to = CVPixelBufferGetIOSurface(dst)?.takeUnretainedValue()
    else { return false }
    guard let src = texture(from, device), let out = texture(to, device),
      let buffer = queue.makeCommandBuffer()
    else { return false }
    if (src.width, src.height) == (out.width, out.height) {
      guard let blit = buffer.makeBlitCommandEncoder() else { return false }
      blit.copy(from: src, to: out)
      blit.endEncoding()
    } else {
      guard let scaler else { return false }
      scaler.encode(commandBuffer: buffer, sourceTexture: src, destinationTexture: out)
    }
    buffer.commit()
    // The simulator recycles the source surface: finish before it does.
    buffer.waitUntilCompleted()
    return buffer.status == .completed
  }

  /// Textures over the simulator's framebuffers and the pool's buffers, by
  /// surface id: wrapping a surface costs more than the copy itself. A
  /// cached texture keeps its surface (and so its id) alive.
  private var textures: [IOSurfaceID: MTLTexture] = [:]

  private func texture(_ surface: IOSurface, _ device: MTLDevice) -> MTLTexture? {
    let id = IOSurfaceGetID(surface)
    let (w, h) = (IOSurfaceGetWidth(surface), IOSurfaceGetHeight(surface))
    if let texture = textures[id], texture.width == w, texture.height == h { return texture }
    // ponytail: a few live surfaces at a time; a full map means they
    // churned, so start over rather than track which are gone.
    if textures.count >= 8 { textures.removeAll() }
    let desc = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    // The scaler writes the pool's buffers from a shader.
    desc.usage = [.shaderRead, .shaderWrite]
    let texture = device.makeTexture(descriptor: desc, iosurface: surface, plane: 0)
    textures[id] = texture
    return texture
  }

  /// The last frame, for the iPhone Duo 3D view.
  var latestBuffer: CVPixelBuffer? {
    lock.lock()
    defer { lock.unlock() }
    return latest
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    guard let latest else { return nil }
    if fresh {
      fresh = false
      shown += 1
    }
    return Unmanaged.passRetained(latest)
  }

  func stop() {
    rewireTimer?.cancel()
    rewireTimer = nil
    queue.sync {
      unregister()
      onFrame = nil
      onSize = nil
      onOrientation = nil
      onFrame3D = nil
      io = nil
      textures.removeAll()
    }
  }
}

// MARK: - Input

/// Touch and hardware buttons through SimulatorKit's legacy HID client.
private final class SimHID {
  private typealias MouseFunc = @convention(c) (
    UnsafePointer<CGPoint>, UnsafePointer<CGPoint>?, UInt32, Int32, CGFloat, CGFloat, UInt32
  ) -> UnsafeMutableRawPointer?
  private typealias ButtonFunc = @convention(c) (Int32, Int32, Int32) -> UnsafeMutableRawPointer?
  /// (target, usagePage, usage, direction): side buttons by their HID codes,
  /// as listed in DeviceKit's chrome.json (same as serve-sim).
  private typealias HIDArbitraryFunc = @convention(c) (UInt32, UInt32, UInt32, UInt32) -> UnsafeMutableRawPointer?
  private typealias SendFunc = @convention(c) (
    AnyObject, Selector, UnsafeMutableRawPointer, ObjCBool, AnyObject?, AnyObject?
  ) -> Void

  private let queue = DispatchQueue(label: "simutil.sim-hid", qos: .userInteractive)
  private let client: NSObject
  private let mouse: MouseFunc
  private let button: ButtonFunc?
  private let hidArbitrary: HIDArbitraryFunc?
  /// (HID keyboard usage, direction 1 down / 2 up).
  private typealias KeyFunc = @convention(c) (UInt32, UInt32) -> UnsafeMutableRawPointer?
  private let key: KeyFunc?
  private let udid: String

  init(device: NSObject, udid: String) throws {
    let any = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
    guard let mousePtr = dlsym(any, "IndigoHIDMessageForMouseNSEvent") else {
      throw SimStreamError("Simulator touch input is unavailable")
    }
    mouse = unsafeBitCast(mousePtr, to: MouseFunc.self)
    button = dlsym(any, "IndigoHIDMessageForButton").map { unsafeBitCast($0, to: ButtonFunc.self) }
    hidArbitrary = dlsym(any, "IndigoHIDMessageForHIDArbitrary").map {
      unsafeBitCast($0, to: HIDArbitraryFunc.self)
    }
    key = dlsym(any, "IndigoHIDMessageForKeyboardArbitrary").map {
      unsafeBitCast($0, to: KeyFunc.self)
    }

    guard let cls = NSClassFromString("_TtC12SimulatorKit24SimDeviceLegacyHIDClient"),
      let initIMP = class_getMethodImplementation(cls, NSSelectorFromString("initWithDevice:error:"))
    else { throw SimStreamError("Simulator HID client is unavailable") }
    typealias InitFunc = @convention(c) (
      AnyObject, Selector, AnyObject, AutoreleasingUnsafeMutablePointer<NSError?>
    ) -> AnyObject?
    var error: NSError?
    let obj = unsafeBitCast(initIMP, to: InitFunc.self)(
      cls.alloc(), NSSelectorFromString("initWithDevice:error:"), device, &error)
    if let error { throw error }
    guard let client = obj as? NSObject else { throw SimStreamError("HID client init failed") }
    self.client = client
    self.udid = udid
  }

  private func send(_ msg: UnsafeMutableRawPointer) {
    let sel = NSSelectorFromString("sendWithMessage:freeWhenDone:completionQueue:completion:")
    guard let imp = class_getMethodImplementation(object_getClass(client)!, sel) else {
      free(msg)
      return
    }
    unsafeBitCast(imp, to: SendFunc.self)(client, sel, msg, ObjCBool(true), nil, nil)
  }

  /// [x]/[y] normalized 0..1. Down and move are both event type 1; up is 2.
  func touch(phase: String, x: Double, y: Double) {
    queue.async { [self] in
      var point = CGPoint(x: x, y: y)
      let type: Int32 = phase == "up" ? 2 : 1
      if let msg = mouse(&point, nil, 0x32, type, 1, 1, 0) { send(msg) }
    }
  }

  func press(_ name: String) {
    queue.async { [self] in
      switch name {
      case "home":
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        p.arguments = ["simctl", "launch", udid, "com.apple.springboard"]
        try? p.run()
      case "lock":
        pressButton(source: 0x1)
      case "recents":
        pressButton(source: 0x0)
        Thread.sleep(forTimeInterval: 0.15)
        pressButton(source: 0x0)
      case "volumeUp":
        pressHID(page: 12, usage: 233)
      case "volumeDown":
        pressHID(page: 12, usage: 234)
      default:
        break
      }
    }
  }

  /// Types [text] as US-layout key presses; returns once all are sent.
  /// ponytail: ASCII only; other characters are skipped (a paste path would
  /// cover Unicode).
  func type(_ text: String) {
    queue.sync { [self] in
      guard let key else { return }
      for ch in text {
        guard let (usage, shift) = Self.usage(for: ch) else { continue }
        let keys: [UInt32] = shift ? [225, usage] : [usage]
        for k in keys { if let msg = key(k, 1) { send(msg) } }
        for k in keys.reversed() { if let msg = key(k, 2) { send(msg) } }
        Thread.sleep(forTimeInterval: 0.02)
      }
    }
  }

  /// Presses Cmd+[letter] (Cmd+C copies, Cmd+V pastes); returns once sent.
  func command(_ letter: Character) {
    queue.sync { [self] in
      guard let key, let (usage, _) = Self.usage(for: letter) else { return }
      let keys: [UInt32] = [227, usage]  // left GUI (Cmd), then the letter
      for k in keys { if let msg = key(k, 1) { send(msg) } }
      for k in keys.reversed() { if let msg = key(k, 2) { send(msg) } }
    }
  }

  /// AppKit function-key characters (NSUpArrowFunctionKey…) and control
  /// characters for keys without a printable form.
  private static let special: [UInt32: UInt32] = [
    0x08: 42, 0x7f: 42, 0x1b: 41,  // backspace, backspace, escape
    0xF700: 82, 0xF701: 81, 0xF702: 80, 0xF703: 79,  // up, down, left, right
    0xF728: 76, 0xF729: 74, 0xF72B: 77,  // forward delete, home, end
    0xF72C: 75, 0xF72D: 78,  // page up, page down
  ]

  /// HID keyboard usage (page 7) of [ch] and whether it needs shift.
  private static func usage(for ch: Character) -> (UInt32, Bool)? {
    if let scalar = ch.unicodeScalars.first, let u = special[scalar.value] {
      return (u, false)
    }
    guard let a = ch.asciiValue else { return nil }
    switch a {
    case 97...122: return (UInt32(a - 97) + 4, false)  // a-z
    case 65...90: return (UInt32(a - 65) + 4, true)  // A-Z
    case 49...57: return (UInt32(a - 49) + 30, false)  // 1-9
    case 48: return (39, false)  // 0
    default: break
    }
    let plain: [Character: UInt32] = [
      "\n": 40, "\t": 43, " ": 44, "-": 45, "=": 46, "[": 47, "]": 48, "\\": 49,
      ";": 51, "'": 52, "`": 53, ",": 54, ".": 55, "/": 56,
    ]
    let shifted: [Character: UInt32] = [
      "!": 30, "@": 31, "#": 32, "$": 33, "%": 34, "^": 35, "&": 36, "*": 37,
      "(": 38, ")": 39, "_": 45, "+": 46, "{": 47, "}": 48, "|": 49, ":": 51,
      "\"": 52, "~": 53, "<": 54, ">": 55, "?": 56,
    ]
    if let u = plain[ch] { return (u, false) }
    if let u = shifted[ch] { return (u, true) }
    return nil
  }

  private func pressButton(source: Int32) {
    guard let button else { return }
    for direction: Int32 in [1, 2] {
      if let msg = button(source, direction, 0x33) { send(msg) }
    }
  }

  /// Down then up of a consumer-page side button (volume: 233 / 234).
  private func pressHID(page: UInt32, usage: UInt32) {
    guard let hidArbitrary else { return }
    for direction: UInt32 in [1, 2] {
      if let msg = hidArbitrary(0x32, page, usage, direction) { send(msg) }
      Thread.sleep(forTimeInterval: 0.05)
    }
  }
}

// MARK: - Accessibility

/// The frontmost app's accessibility tree through the private
/// AccessibilityPlatformTranslation framework, the way idb reads it: the
/// translator asks this delegate to carry each request to the simulator.
private final class SimAccessibility: NSObject {
  static let shared = SimAccessibility()

  private let replies = DispatchQueue(label: "simutil.sim-ax.reply")
  private let lock = NSLock()
  private var devices: [String: NSObject] = [:]

  /// Each simulator's last listed elements (index = handle) and the token
  /// their translations carry, for press(udid:handle:).
  private var listed: [String: (token: String, elements: [NSObject])] = [:]

  private var translatorValue: NSObject??

  /// Set up once even when two simulators look up labels at the same time
  /// (a lazy var's first access is not synchronized).
  private var translator: NSObject? {
    lock.lock()
    defer { lock.unlock() }
    if let value = translatorValue { return value }
    let value = makeTranslator()
    translatorValue = value
    return value
  }

  private func makeTranslator() -> NSObject? {
    _ = dlopen(
      "/System/Library/PrivateFrameworks/AccessibilityPlatformTranslation.framework/AccessibilityPlatformTranslation",
      RTLD_NOW)
    guard let cls = NSClassFromString("AXPTranslator") as? NSObject.Type,
      let t = cls.perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue()
        as? NSObject
    else { return nil }
    Self.set(t, "bridgeTokenDelegate", self)
    Self.set(t, "supportsDelegateTokens", true)
    Self.set(t, "accessibilityEnabled", true)
    return t
  }

  /// KVC set that skips keys this OS version lacks instead of raising.
  private static func set(_ obj: NSObject, _ key: String, _ value: Any?) {
    let setter = "set\(key.prefix(1).uppercased())\(key.dropFirst()):"
    if obj.responds(to: NSSelectorFromString(setter)) { obj.setValue(value, forKey: key) }
  }

  @objc(accessibilityTranslationDelegateBridgeCallbackWithToken:)
  func bridgeCallback(token: NSString) -> @convention(block) (AnyObject) -> AnyObject? {
    lock.lock()
    let device = devices[token as String]
    lock.unlock()
    return { [replies] request in
      guard let device else { return nil }
      typealias SendFunc = @convention(c) (
        AnyObject, Selector, AnyObject, DispatchQueue,
        @escaping @convention(block) (AnyObject?) -> Void
      ) -> Void
      let sel = NSSelectorFromString(
        "sendAccessibilityRequestAsync:completionQueue:completionHandler:")
      guard device.responds(to: sel) else { return nil }
      let done = DispatchSemaphore(value: 0)
      var response: AnyObject?
      unsafeBitCast(device.method(for: sel), to: SendFunc.self)(device, sel, request, replies) {
        response = $0
        done.signal()
      }
      _ = done.wait(timeout: .now() + 10)
      return response
    }
  }

  @objc(accessibilityTranslationConvertPlatformFrameToSystem:withToken:)
  func convertFrame(_ rect: CGRect, token: NSString) -> CGRect { rect }

  @objc(accessibilityTranslationRootParentWithToken:)
  func rootParent(token: NSString) -> AnyObject? { nil }

  /// Labelled elements with frames normalized to the app's frame (the
  /// screen). Blocks while the simulator answers; call off the main thread.
  /// AXPress on element [handle] of [udid]'s last listing.
  func press(device: NSObject, udid: String, handle: Int) -> Bool {
    lock.lock()
    let entry = listed[udid]
    lock.unlock()
    guard let entry, handle >= 0, handle < entry.elements.count else { return false }
    lock.lock()
    devices[entry.token] = device
    lock.unlock()
    defer {
      lock.lock()
      devices.removeValue(forKey: entry.token)
      lock.unlock()
    }
    let element = entry.elements[handle]
    typealias PressFunc = @convention(c) (AnyObject, Selector) -> Bool
    let sel = NSSelectorFromString("accessibilityPerformPress")
    guard element.responds(to: sel) else { return false }
    return unsafeBitCast(element.method(for: sel), to: PressFunc.self)(element, sel)
  }

  func elements(device: NSObject, udid: String) throws -> [[String: Any]] {
    guard let translator else {
      throw SimStreamError("Accessibility translation is unavailable")
    }
    let token = UUID().uuidString
    lock.lock()
    devices[token] = device
    lock.unlock()
    defer {
      lock.lock()
      devices.removeValue(forKey: token)
      lock.unlock()
    }
    typealias FrontmostFunc = @convention(c) (AnyObject, Selector, UInt32, NSString) -> AnyObject?
    let frontSel = NSSelectorFromString("frontmostApplicationWithDisplayId:bridgeDelegateToken:")
    guard translator.responds(to: frontSel),
      let translation = unsafeBitCast(
        translator.method(for: frontSel), to: FrontmostFunc.self)(
          translator, frontSel, 0, token as NSString) as? NSObject
    else { throw SimStreamError("No app in front") }
    Self.set(translation, "bridgeDelegateToken", token)
    guard
      let root = translator.perform(
        NSSelectorFromString("macPlatformElementFromTranslation:"), with: translation)?
        .takeUnretainedValue() as? NSObject
    else { throw SimStreamError("No accessibility element for the app") }

    let screen = frame(root, token: token)
    guard screen.width > 0, screen.height > 0 else { throw SimStreamError("App has no frame") }
    var out: [[String: Any]] = []
    var kept: [NSObject] = []
    defer {
      lock.lock()
      listed[udid] = (token, kept)
      lock.unlock()
    }
    var stack: [(NSObject, Int)] = [(root, 0)]
    while let (element, depth) = stack.popLast(), out.count < 2000 {
      let f = frame(element, token: token)
      let label = string(element, "accessibilityLabel")
      let id = string(element, "accessibilityIdentifier")
      let value = string(element, "accessibilityValue")
      if element !== root, !(label.isEmpty && id.isEmpty && value.isEmpty),
        f.width > 0, f.height > 0
      {
        kept.append(element)
        out.append([
          "handle": kept.count - 1,
          "label": label, "id": id, "value": value,
          "role": string(element, "accessibilityRole"),
          "left": (f.minX - screen.minX) / screen.width,
          "top": (f.minY - screen.minY) / screen.height,
          "right": (f.maxX - screen.minX) / screen.width,
          "bottom": (f.maxY - screen.minY) / screen.height,
        ])
      }
      guard depth < 64,
        let children = element.perform(NSSelectorFromString("accessibilityChildren"))?
          .takeUnretainedValue() as? [NSObject]
      else { continue }
      // Reversed so the stack visits children in screen order.
      for child in children.reversed() { stack.append((child, depth + 1)) }
    }
    return out
  }

  /// [element]'s frame; tags its translation with [token] first so the
  /// query reaches the right simulator.
  private func frame(_ element: NSObject, token: String) -> CGRect {
    if element.responds(to: NSSelectorFromString("translation")),
      let translation = element.value(forKey: "translation") as? NSObject
    {
      Self.set(translation, "bridgeDelegateToken", token)
    }
    typealias FrameFunc = @convention(c) (AnyObject, Selector) -> CGRect
    let sel = NSSelectorFromString("accessibilityFrame")
    guard element.responds(to: sel) else { return .zero }
    return unsafeBitCast(element.method(for: sel), to: FrameFunc.self)(element, sel)
  }

  private func string(_ element: NSObject, _ name: String) -> String {
    let sel = NSSelectorFromString(name)
    guard element.responds(to: sel), let v = element.perform(sel)?.takeUnretainedValue() else {
      return ""
    }
    return (v as? String) ?? (v as? NSAttributedString)?.string ?? "\(v)"
  }
}

// MARK: - Device chrome

/// Apple's own Simulator device frame for a simulator, read from Xcode's
/// DeviceKit chrome bundles at runtime (nothing is bundled with the app).
private enum SimChrome {
  /// Renders a PDF from [dir] into an `NSImage` sized in points.
  private static func image(_ name: String, in dir: URL) -> NSImage? {
    NSImage(contentsOf: dir.appendingPathComponent("\(name).pdf"))
  }

  private static func png(size: NSSize, scale: CGFloat, draw: () -> Void) -> Data? {
    guard let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
      pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
      bitsPerPixel: 0)
    else { return nil }
    rep.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
  }

  /// `{composite + bodyWidth/bodyHeight | nineSlice + corner, insets, mask?,
  /// screenWidth, screenHeight}` in points, or nil without chrome.
  /// Same sources as serve-sim's `devicekit-chrome.ts`.
  static func load(device: NSObject) -> [String: Any]? {
    SimFrameworks.deviceType(of: device).flatMap(load(type:))
  }

  /// The chrome of simulator device type [type] (also used for real devices
  /// of the same model).
  static func load(type: NSObject) -> [String: Any]? {
    guard let bundle = type.value(forKey: "bundlePath") as? String
    else { return nil }
    let resources = URL(fileURLWithPath: bundle).appendingPathComponent("Contents/Resources")
    guard let profile = NSDictionary(contentsOf: resources.appendingPathComponent("profile.plist")),
      let chromeId = profile["chromeIdentifier"] as? String,
      let name = chromeId.split(separator: ".").last
    else { return nil }
    let dir = URL(fileURLWithPath: "/Library/Developer/DeviceKit/Chrome/\(name).devicechrome/Contents/Resources")
    guard let data = try? Data(contentsOf: dir.appendingPathComponent("chrome.json")),
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let images = json["images"] as? [String: Any],
      let sizing = images["sizing"] as? [String: Any],
      let tl = image(images["topLeft"] as? String ?? "", in: dir),
      let tr = image(images["topRight"] as? String ?? "", in: dir),
      let bl = image(images["bottomLeft"] as? String ?? "", in: dir),
      let br = image(images["bottomRight"] as? String ?? "", in: dir),
      let top = image(images["top"] as? String ?? "", in: dir),
      let bottom = image(images["bottom"] as? String ?? "", in: dir),
      let left = image(images["left"] as? String ?? "", in: dir),
      let right = image(images["right"] as? String ?? "", in: dir)
    else { return nil }

    let border = (json["paths"] as? [String: Any])?["simpleOutsideBorder"] as? [String: Any]
    var result: [String: Any] = [
      "insets": [
        "top": sizing["topHeight"] as? Double ?? 0,
        "left": sizing["leftWidth"] as? Double ?? 0,
        "bottom": sizing["bottomHeight"] as? Double ?? 0,
        "right": sizing["rightWidth"] as? Double ?? 0,
      ],
      "outerRadius": border?["cornerRadiusX"] as? Double ?? 0,
    ]
    let scaleSel = NSSelectorFromString("mainScreenScale")
    if let pixels = SimFrameworks.mainScreenSize(type: type), type.responds(to: scaleSel) {
      typealias GetScale = @convention(c) (AnyObject, Selector) -> Float
      let scale = CGFloat(unsafeBitCast(type.method(for: scaleSel), to: GetScale.self)(type, scaleSel))
      if scale > 0 {
        result["screenWidth"] = Double(pixels.width / scale)
        result["screenHeight"] = Double(pixels.height / scale)
      }
    }

    // A chrome can serve several screen sizes (phone12: Pro Max and Air);
    // its composite body only fits one, so other sizes use the nine-slice.
    func fits(_ body: NSSize) -> Bool {
      guard let w = result["screenWidth"] as? Double,
        let h = result["screenHeight"] as? Double
      else { return true }
      let sideX = (sizing["leftWidth"] as? Double ?? 0) + (sizing["rightWidth"] as? Double ?? 0)
      let sideY = (sizing["topHeight"] as? Double ?? 0) + (sizing["bottomHeight"] as? Double ?? 0)
      return abs(Double(body.width) - w - sideX) <= 6 && abs(Double(body.height) - h - sideY) <= 6
    }
    if let compositeName = images["composite"] as? String,
      let composite = image(compositeName, in: dir),
      fits(composite.size),
      let compositePng = png(size: composite.size, scale: 3, draw: {
        composite.draw(in: NSRect(origin: .zero, size: composite.size))
      })
    {
      result["composite"] = FlutterStandardTypedData(bytes: compositePng)
      result["bodyWidth"] = Double(composite.size.width)
      result["bodyHeight"] = Double(composite.size.height)
    } else {
      // Corners are not always square (home-button phones: 97x111).
      let cw = tl.size.width, ch = tl.size.height
      guard let nineSlice = png(size: NSSize(width: cw * 2 + 1, height: ch * 2 + 1), scale: 3, draw: {
        tl.draw(in: NSRect(x: 0, y: ch + 1, width: cw, height: ch))
        top.draw(in: NSRect(x: cw, y: ch + 1, width: 1, height: ch))
        tr.draw(in: NSRect(x: cw + 1, y: ch + 1, width: cw, height: ch))
        left.draw(in: NSRect(x: 0, y: ch, width: cw, height: 1))
        right.draw(in: NSRect(x: cw + 1, y: ch, width: cw, height: 1))
        bl.draw(in: NSRect(x: 0, y: 0, width: cw, height: ch))
        bottom.draw(in: NSRect(x: cw, y: 0, width: 1, height: ch))
        br.draw(in: NSRect(x: cw + 1, y: 0, width: cw, height: ch))
      }) else { return nil }
      result["nineSlice"] = FlutterStandardTypedData(bytes: nineSlice)
      result["cornerWidth"] = Double(cw)
      result["cornerHeight"] = Double(ch)
    }


    if let maskName = profile["framebufferMask"] as? String,
      let mask = image(maskName, in: resources),
      let maskPng = png(size: mask.size, scale: 1, draw: {
        mask.draw(in: NSRect(origin: .zero, size: mask.size))
      })
    {
      result["mask"] = FlutterStandardTypedData(bytes: maskPng)
    }
    let capabilities = NSDictionary(contentsOf: resources.appendingPathComponent("capabilities.plist"))
    result["dynamicIsland"] =
      (capabilities?["capabilities"] as? [String: Any])?["DeviceSupportsDynamicIsland"] as? Bool
      ?? false

    // Side buttons drawn around the body (inside devicePadding), placed by
    // their chrome.json anchor and offsets.
    let padding = images["devicePadding"] as? [String: Double] ?? [:]
    result["devicePadding"] = [
      "top": padding["top"] ?? 0, "left": padding["left"] ?? 0,
      "bottom": padding["bottom"] ?? 0, "right": padding["right"] ?? 0,
    ]
    func render(_ name: String?) -> (NSSize, Data)? {
      guard let name, let img = image(name, in: dir),
        let data = png(size: img.size, scale: 3, draw: {
          img.draw(in: NSRect(origin: .zero, size: img.size))
        })
      else { return nil }
      return (img.size, data)
    }
    func point(_ offsets: [String: Any]?, _ key: String) -> [String: Double] {
      let p = offsets?[key] as? [String: Double]
      return ["x": p?["x"] ?? 0, "y": p?["y"] ?? 0]
    }
    result["inputs"] = (json["inputs"] as? [[String: Any]] ?? []).compactMap { input -> [String: Any]? in
      guard let name = input["name"] as? String,
        let up = render(input["image"] as? String)
      else { return nil }
      let offsets = input["offsets"] as? [String: Any]
      var out: [String: Any] = [
        "name": name,
        "anchor": input["anchor"] as? String ?? "left",
        "align": input["align"] as? String ?? "leading",
        "onTop": input["onTop"] as? Bool ?? false,
        "width": Double(up.0.width), "height": Double(up.0.height),
        "normal": point(offsets, "normal"), "rollover": point(offsets, "rollover"),
        "image": FlutterStandardTypedData(bytes: up.1),
      ]
      if let down = render(input["imageDown"] as? String) {
        out["imageDown"] = FlutterStandardTypedData(bytes: down.1)
      }
      return out
    }
    return result
  }
}

// MARK: - Plugin

struct SimStreamError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

/// `simutil/ios_stream` channel: start(udid) → {textureId, width, height},
/// chrome(udid, model?) → device frame (of a hardware model when given),
/// stop(udid), touch(udid, phase, x, y), press(udid, button),
/// hinge(udid, angle) and rotate(udid, direction) on an iPhone Duo (start
/// then also returns duo, hinge),
/// frames(udid) → frames shown.
/// Pushed back: `size` (framebuffer size changes) and `orientation`
/// (udid, orientation: the UI orientation, 1 portrait, 2 upside down,
/// 3 landscape left, 4 landscape right; on an iPhone Duo instead turns: the
/// device's clockwise quarter turns from portrait).
final class SimStreamPlugin: NSObject, FlutterPlugin {
  private let textures: FlutterTextureRegistry
  private let channel: FlutterMethodChannel
  private var sessions:
    [String: (capture: SimCapture, hid: SimHID?, duo: DuoBridge?, textureId: Int64)] = [:]

  private var views3d: [String: (view: Duo3D, textureId: Int64)] = [:]

  init(textures: FlutterTextureRegistry, channel: FlutterMethodChannel) {
    self.textures = textures
    self.channel = channel
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "simutil/ios_stream", binaryMessenger: registrar.messenger)
    let plugin = SimStreamPlugin(textures: registrar.textures, channel: channel)
    registrar.addMethodCallDelegate(plugin, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    guard let udid = args["udid"] as? String else {
      return result(FlutterError(code: "args", message: "udid required", details: nil))
    }
    switch call.method {
    case "start":
      do { result(try start(udid: udid)) } catch {
        result(FlutterError(code: "start", message: error.localizedDescription, details: nil))
      }
    case "stop":
      stop(udid: udid)
      result(nil)
    case "touch":
      let phase = args["phase"] as? String ?? "up"
      let x = args["x"] as? Double ?? 0, y = args["y"] as? Double ?? 0
      if let session = sessions[udid], let duo = session.duo {
        if let (panel, turns) = session.capture.shownPanel {
          let p = SimDuo.panelPoint(x: x, y: y, quarterTurns: turns)
          duo.touch(panel, phase: phase, x: p.0, y: p.1)
        }
      } else {
        sessions[udid]?.hid?.touch(phase: phase, x: x, y: y)
      }
      result(nil)
    case "duo3d_open":
      do {
        result(try open3d(udid: udid, width: args["width"] as? Int ?? 0, height: args["height"] as? Int ?? 0))
      } catch {
        result(FlutterError(code: "duo3d", message: error.localizedDescription, details: nil))
      }
    case "duo3d_size":
      views3d[udid]?.view.resize(width: args["width"] as? Int ?? 0, height: args["height"] as? Int ?? 0)
      result(nil)
    case "duo3d_touch":
      result(
        views3d[udid]?.view.touch(
          phase: args["phase"] as? String ?? "up",
          x: args["x"] as? Double ?? 0, y: args["y"] as? Double ?? 0) ?? false)
    case "duo3d_close":
      close3d(udid: udid)
      result(nil)
    case "hinge":
      // Sweeps from the shown panel's pose the first time: open when the
      // inner panel is lit, closed otherwise.
      guard let session = sessions[udid], let duo = session.duo else {
        return result(FlutterError(code: "hinge", message: "Not an iPhone Duo", details: nil))
      }
      let open = session.capture.shownPanel?.0 == .inner
      duo.hinge(to: args["angle"] as? Double ?? 180, from: open ? 180 : 0)
      result(nil)
    case "rotate":
      guard let duo = sessions[udid]?.duo else {
        return result(FlutterError(code: "rotate", message: "Not an iPhone Duo", details: nil))
      }
      do {
        try duo.rotate(right: args["direction"] as? String == "right")
        result(nil)
      } catch {
        result(FlutterError(code: "rotate", message: error.localizedDescription, details: nil))
      }
    case "chrome":
      // A real device's frame comes from the simulator type of its model.
      if let model = args["model"] as? String {
        result(SimFrameworks.deviceType(model: model).flatMap(SimChrome.load(type:)))
      } else {
        result(SimFrameworks.device(udid: udid).flatMap(SimChrome.load(device:)))
      }
    case "press":
      sessions[udid]?.hid?.press(args["button"] as? String ?? "")
      result(nil)
    case "frames":
      result(sessions[udid]?.capture.framesShown ?? 0)
    case "view_size":
      sessions[udid]?.capture.setViewSize(args["width"] as? Int ?? 0, args["height"] as? Int ?? 0)
      result(nil)
    case "type":
      guard let hid = sessions[udid]?.hid else {
        return result(FlutterError(code: "type", message: "No input for \(udid)", details: nil))
      }
      let text = args["text"] as? String ?? ""
      DispatchQueue.global(qos: .userInitiated).async {
        hid.type(text)
        DispatchQueue.main.async { result(nil) }
      }
    case "command":
      guard let hid = sessions[udid]?.hid,
        let letter = (args["key"] as? String)?.first
      else {
        return result(FlutterError(code: "command", message: "No input for \(udid)", details: nil))
      }
      DispatchQueue.global(qos: .userInitiated).async {
        hid.command(letter)
        DispatchQueue.main.async { result(nil) }
      }
    case "press_element":
      let handle = args["handle"] as? Int ?? -1
      DispatchQueue.global(qos: .userInitiated).async {
        let pressed = SimFrameworks.device(udid: udid).map {
          SimAccessibility.shared.press(device: $0, udid: udid, handle: handle)
        } ?? false
        DispatchQueue.main.async { result(pressed) }
      }
    case "accessibility":
      DispatchQueue.global(qos: .userInitiated).async {
        let reply: Any
        if let device = SimFrameworks.device(udid: udid) {
          do { reply = try SimAccessibility.shared.elements(device: device, udid: udid) } catch {
            reply = FlutterError(code: "accessibility", message: "\(error)", details: nil)
          }
        } else {
          reply = FlutterError(
            code: "accessibility", message: "Simulator \(udid) not found", details: nil)
        }
        DispatchQueue.main.async { result(reply) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func start(udid: String) throws -> [String: Any] {
    stop(udid: udid)
    guard let device = SimFrameworks.device(udid: udid) else {
      throw SimStreamError("Simulator \(udid) not found")
    }
    guard (device.value(forKey: "stateString") as? String) == "Booted" else {
      throw SimStreamError("Simulator is not booted")
    }
    let capture = SimCapture()
    let textureId = textures.register(capture)
    // One main-thread hop per batch of frames, not per frame.
    let pending = NSLock()
    var scheduled = false
    capture.onFrame = { [weak self] in
      pending.lock()
      defer { pending.unlock() }
      if scheduled { return }
      scheduled = true
      DispatchQueue.main.async {
        pending.lock()
        scheduled = false
        pending.unlock()
        self?.textures.textureFrameAvailable(textureId)
      }
    }
    capture.onSize = { [weak self] w, h in
      DispatchQueue.main.async {
        self?.channel.invokeMethod("size", arguments: ["udid": udid, "width": w, "height": h])
      }
    }
    capture.onDuoTurns = { [weak self] turns in
      DispatchQueue.main.async {
        self?.channel.invokeMethod("orientation", arguments: ["udid": udid, "turns": turns])
      }
    }
    capture.onOrientation = { [weak self] value in
      DispatchQueue.main.async {
        self?.channel.invokeMethod(
          "orientation", arguments: ["udid": udid, "orientation": Int(value)])
      }
    }
    do {
      if DuoPanel.isDuo(device) { capture.duo = try DuoBridge(udid: udid) }
      try capture.start(device: device)
    } catch {
      capture.duo?.stop()
      textures.unregisterTexture(textureId)
      throw error
    }
    sessions[udid] = (capture, try? SimHID(device: device, udid: udid), capture.duo, textureId)
    let main = SimFrameworks.mainScreenSize(device) ?? .zero
    // A Duo's first frame waits for its rotation: its size comes as an event.
    let size = capture.size ?? (capture.duo != nil ? (0, 0) : (Int(main.width), Int(main.height)))
    var reply: [String: Any] = ["textureId": textureId, "width": size.0, "height": size.1]
    if let duo = capture.duo {
      reply["duo"] = true
      reply["hinge"] = duo.angle ?? (capture.shownPanel?.0 == .inner ? 180 : 0)
    }
    return reply
  }

  /// Opens the iPhone Duo 3D view of a running Duo stream, drawn at
  /// [width] x [height] pixels; returns its texture id.
  private func open3d(udid: String, width: Int, height: Int) throws -> Int64 {
    close3d(udid: udid)
    guard let session = sessions[udid], let bridge = session.duo else {
      throw SimStreamError("Not an iPhone Duo stream")
    }
    let view = try Duo3D(capture: session.capture, bridge: bridge)
    let textureId = textures.register(view)
    let pending = NSLock()
    var scheduled = false
    view.onFrame = { [weak self] in
      pending.lock()
      defer { pending.unlock() }
      if scheduled { return }
      scheduled = true
      DispatchQueue.main.async {
        pending.lock()
        scheduled = false
        pending.unlock()
        self?.textures.textureFrameAvailable(textureId)
      }
    }
    bridge.onAngle = { [weak view] in view?.setNeedsRender() }
    session.capture.setOnFrame3D { [weak view] in view?.setNeedsRender() }
    view.resize(width: width, height: height)
    views3d[udid] = (view, textureId)
    return textureId
  }

  private func close3d(udid: String) {
    guard let entry = views3d.removeValue(forKey: udid) else { return }
    sessions[udid]?.capture.setOnFrame3D(nil)
    sessions[udid]?.duo?.onAngle = nil
    entry.view.onFrame = nil
    textures.unregisterTexture(entry.textureId)
  }

  private func stop(udid: String) {
    close3d(udid: udid)
    guard let session = sessions.removeValue(forKey: udid) else { return }
    session.capture.stop()
    session.duo?.stop()
    textures.unregisterTexture(session.textureId)
  }
}
