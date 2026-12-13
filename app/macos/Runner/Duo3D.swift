// iPhone Duo in 3D: Apple's own model of the device (V68.usdz, read from
// the installed Xcode, never bundled) drawn with SceneKit into a Flutter
// texture, its hinge posed from the simulator's angle and the lit panel's
// framebuffer on its screen. Touches are traced onto the screens.
//
// What the model holds (learned from x86sim, whose code is not used here):
// the screens are the emissive meshes, the inner one spanning both halves;
// a skeletal animation folds it from flat (frame 0) to closed (frame 120)
// at 1.5° per frame.

import AppKit
import CoreVideo
import FlutterMacOS
import Metal
import SceneKit
import simd

final class Duo3D: NSObject, FlutterTexture {
  /// The model's frame rate and fold rate (see the file comment).
  private static let framesPerSecond = 24.0
  private static let degreesPerFrame = 1.5

  /// Screen rectangles in model space with the device flat: y is the
  /// screen plane, top edge at -z. The right half folds about the z axis
  /// through (0, hingeY), counter-clockwise seen from +z.
  private static let inner = (x: -7.8986, width: 15.7971, z: -5.5412, height: 11.0824, y: 0.2494)
  private static let outer = (x: -7.9725, width: 7.7386, z: -5.6150, height: 11.2299, y: -0.2754)
  private static let hingeY = 0.25

  private let capture: SimCapture
  private let bridge: DuoBridge
  private let device: MTLDevice
  private let commands: MTLCommandQueue
  private let renderer: SCNRenderer
  private let animated: SCNNode
  private let clip: SCNAnimation
  private let innerScreen: SCNMaterial
  private let outerScreen: SCNMaterial
  private let camera = SCNNode()
  private let queue = DispatchQueue(label: "simutil.duo3d", qos: .userInteractive)
  private var textureCache: CVMetalTextureCache?

  private let lock = NSLock()
  private var latest: CVPixelBuffer?
  private var scheduled = false

  // Render queue state.
  private var pool: CVPixelBufferPool?
  private var size = (0, 0)
  private var multisample: MTLTexture?
  private var depth: MTLTexture?
  private var posedAngle = -1.0
  /// What is drawn, eased toward the simulator's state (see [advance]).
  private var drawn: (angle: Double, facing: Double)?
  private var lastTick = 0.0
  /// The lit panel once it has stayed lit a moment, and the candidate.
  private var settledPanel: DuoPanel?
  private var litSince: (panel: DuoPanel?, time: Double) = (nil, 0)
  private var basis = (eye: SIMD3<Double>(), forward: SIMD3<Double>(), right: SIMD3<Double>(), up: SIMD3<Double>())
  private var touching: DuoPanel?

  /// Called (off the main thread) when a new frame is ready.
  var onFrame: (() -> Void)?

  static var modelURL: URL {
    URL(fileURLWithPath: SimFrameworks.developerDir).appendingPathComponent(
      "../SharedFrameworks/DeviceKit.framework/Versions/A/PlugIns/"
        + "CoreDevicePopDeviceKitExtension.devicekitplugin/Contents/Resources/V68.usdz"
    ).standardizedFileURL
  }

  init(capture: SimCapture, bridge: DuoBridge) throws {
    guard FileManager.default.fileExists(atPath: Self.modelURL.path) else {
      throw SimStreamError("This Xcode has no iPhone Duo model (V68.usdz)")
    }
    guard let device = MTLCreateSystemDefaultDevice(), let commands = device.makeCommandQueue()
    else { throw SimStreamError("Metal is unavailable") }
    let scene = try SCNScene(url: Self.modelURL, options: nil)
    var animated: SCNNode?
    var inner: SCNMaterial?
    var outer: SCNMaterial?
    scene.rootNode.enumerateHierarchy { node, _ in
      if !node.animationKeys.isEmpty { animated = node }
      // The two meshes with a texture as emission: the screens.
      guard let material = node.geometry?.firstMaterial, material.emission.contents is URL
      else { return }
      if node.boundingBox.min.y > 0 { inner = material } else { outer = material }
    }
    guard let animated, let key = animated.animationKeys.first,
      let clip = animated.animationPlayer(forKey: key)?.animation, let inner, let outer
    else { throw SimStreamError("Unexpected iPhone Duo model") }
    animated.removeAllAnimations()
    for screen in [inner, outer] {
      screen.emission.contents = NSColor.black
      screen.diffuse.contents = NSColor.black
      screen.lightingModel = .constant
    }
    camera.camera = SCNCamera()
    camera.camera?.fieldOfView = 30
    camera.camera?.zNear = 1
    camera.camera?.zFar = 500
    scene.rootNode.addChildNode(camera)
    renderer = SCNRenderer(device: device, options: nil)
    renderer.scene = scene
    renderer.autoenablesDefaultLighting = true
    renderer.pointOfView = camera

    self.capture = capture
    self.bridge = bridge
    self.device = device
    self.commands = commands
    self.animated = animated
    self.clip = clip
    innerScreen = inner
    outerScreen = outer
    super.init()
    CVMetalTextureCacheCreate(nil, nil, device, nil, &textureCache)
  }

  // MARK: Control (any thread)

  func resize(width: Int, height: Int) {
    queue.async { [self] in
      size = (max(1, width), max(1, height))
      pool = nil
    }
    setNeedsRender()
  }

  /// A pointer at ([x], [y]), normalized to the view: down picks the screen
  /// under it (false when none); move and up follow that screen.
  func touch(phase: String, x: Double, y: Double) -> Bool {
    queue.sync { [self] in
      if phase == "down" { touching = nil }
      guard let (panel, u, v) = hit(x: x, y: y, panel: phase == "down" ? nil : touching)
      else { return false }
      if phase == "down" { touching = panel }
      // The screen shows the panel as held in portrait (see SimCapture).
      let point = SimDuo.panelPoint(x: u, y: v, quarterTurns: panel.portraitTurns)
      bridge.touch(panel, phase: phase, x: min(1, max(0, point.0)), y: min(1, max(0, point.1)))
      if phase == "up" { touching = nil }
      return true
    }
  }

  func setNeedsRender() {
    lock.lock()
    defer { lock.unlock() }
    if scheduled { return }
    scheduled = true
    queue.async { [self] in
      lock.lock()
      scheduled = false
      lock.unlock()
      render()
    }
  }

  func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    return latest.map { Unmanaged.passRetained($0) }
  }

  // MARK: Rendering (render queue)

  /// The hinge angle to draw: the last one sent, else the lit panel's pose.
  private var targetAngle: Double {
    bridge.angle ?? (capture.shownPanel?.0 == .inner ? 180 : 0)
  }

  /// The drawn hinge angle.
  private var angle: Double { drawn?.angle ?? targetAngle }

  /// Moves the drawn hinge and camera toward the simulator's state at a
  /// steady pace, so a fast sweep (and the camera's half turn inside 30°
  /// of it) reads as motion instead of a jump. True while still moving.
  private func advance() -> Bool {
    let now = CACurrentMediaTime()
    let dt = min(0.05, now - lastTick)
    lastTick = now
    let a = targetAngle
    // Which panel SpringBoard lights between 55° and 100° depends on the
    // way the hinge moved, and flips back and forth during a sweep: face
    // the one that has stayed lit for 0.25 s.
    let lit = capture.shownPanel?.0
    if lit != litSince.panel { litSince = (lit, now) }
    if now - litSince.time >= 0.25 { settledPanel = lit }
    let facing: Double =
      a >= 100 ? 1 : a <= 55 ? 0 : (settledPanel ?? (a >= 85 ? .inner : .outer)) == .inner ? 1 : 0
    guard var d = drawn else {
      drawn = (a, facing)
      return false
    }
    func step(_ from: Double, _ to: Double, _ rate: Double) -> Double {
      from + min(abs(to - from), rate * dt) * (to > from ? 1 : -1)
    }
    d.angle = step(d.angle, a, 300)  // degrees per second
    d.facing = step(d.facing, facing, 2.2)  // half turns per second
    drawn = d
    // Keep ticking until a lit panel settles.
    return d.angle != a || d.facing != facing || settledPanel != lit
  }

  private func pose(_ angle: Double) {
    guard angle != posedAngle else { return }
    posedAngle = angle
    // A fresh paused player per pose: a running one ignores a new offset.
    animated.removeAnimation(forKey: "pose")
    guard let animation = clip.copy() as? SCNAnimation else { return }
    animation.timeOffset = (180 - angle) / Self.degreesPerFrame / Self.framesPerSecond
    let player = SCNAnimationPlayer(animation: animation)
    player.speed = 0
    animated.addAnimationPlayer(player, forKey: "pose")
    player.play()
  }

  /// Looks at the inner screen along the line between its two halves (face
  /// on when open, like an open book when half open), at the outer one
  /// when closed, turning around the device's long axis in between (55°
  /// to 85°, where SpringBoard swaps screens). Then backs off until every
  /// corner of the posed device fits a view of [aspect], with a margin.
  private func placeCamera(aspect: Double) {
    let theta = (180 - angle) * .pi / 180
    let inner = drawn?.facing ?? 1
    let spin = theta / 2 * inner + .pi * (1 - inner)
    let toEye = SIMD3<Double>(-sin(spin), cos(spin), 0)
    let up = SIMD3<Double>(0, 0, -1)  // the device's top
    let right = simd_normalize(simd_cross(-toEye, up))

    // Each half as a box: 8.3 wide, 11.9 tall, 0.6 thick; the right one
    // turned by theta about the hinge.
    var corners: [SIMD3<Double>] = []
    for x in [-8.3, 0.0, 8.3] {
      for y in [-0.3, 0.3] {
        for z in [-5.95, 5.95] {
          if x <= 0 { corners.append(SIMD3(x, y, z)) }
          if x >= 0 {
            let h = y - Self.hingeY
            corners.append(
              SIMD3(x * cos(theta) - h * sin(theta), x * sin(theta) + h * cos(theta) + Self.hingeY, z))
          }
        }
      }
    }
    let low = corners.reduce(corners[0]) { simd_min($0, $1) }
    let high = corners.reduce(corners[0]) { simd_max($0, $1) }
    let target = (low + high) / 2
    let tanV = tan(15 * Double.pi / 180) * 0.92
    let tanH = tanV * aspect
    var distance = 1.0
    for corner in corners {
      let d = corner - target
      let depth = simd_dot(d, toEye)
      distance = max(
        distance, abs(simd_dot(d, right)) / tanH + depth, abs(simd_dot(d, up)) / tanV + depth)
    }
    let eye = target + toEye * distance
    let forward = -toEye
    basis = (eye, forward, right, up)
    camera.simdPosition = SIMD3<Float>(eye)
    camera.simdLook(
      at: SIMD3<Float>(target), up: SIMD3<Float>(up), localFront: SIMD3<Float>(0, 0, -1))
  }

  private func screenTexture(_ buffer: CVPixelBuffer) -> (MTLTexture, CVMetalTexture)? {
    guard let textureCache else { return nil }
    var out: CVMetalTexture?
    CVMetalTextureCacheCreateTextureFromImage(
      nil, textureCache, buffer, nil, .bgra8Unorm_srgb,
      CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer), 0, &out)
    guard let out, let texture = CVMetalTextureGetTexture(out) else { return nil }
    return (texture, out)
  }

  /// The multisample and depth targets are never stored (resolved or
  /// dropped), so on Apple GPUs they live in tile memory only, not RAM.
  private static let scratch: MTLStorageMode =
    MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) == true ? .memoryless : .private

  private func render() {
    let (w, h) = size
    guard w > 0, h > 0 else { return }
    if pool == nil {
      let attrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: w,
        kCVPixelBufferHeightKey as String: h,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        kCVPixelBufferMetalCompatibilityKey as String: true,
      ]
      CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
      let ms = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm_srgb, width: w, height: h, mipmapped: false)
      ms.textureType = .type2DMultisample
      ms.sampleCount = 4
      ms.usage = .renderTarget
      ms.storageMode = Self.scratch
      multisample = device.makeTexture(descriptor: ms)
      let dd = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
      dd.textureType = .type2DMultisample
      dd.sampleCount = 4
      dd.usage = .renderTarget
      dd.storageMode = Self.scratch
      depth = device.makeTexture(descriptor: dd)
    }
    var out: CVPixelBuffer?
    guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) == kCVReturnSuccess,
      let out, let (target, targetRef) = screenTexture(out),
      let commandBuffer = commands.makeCommandBuffer()
    else { return }

    let moving = advance()
    pose(angle)
    placeCamera(aspect: Double(w) / Double(h))
    var keep: [CVMetalTexture] = [targetRef]
    let lit = capture.shownPanel?.0
    for (panel, material) in [(DuoPanel.inner, innerScreen), (.outer, outerScreen)] {
      if panel == lit, let buffer = capture.latestBuffer, let (texture, ref) = screenTexture(buffer)
      {
        material.emission.contents = texture
        keep.append(ref)
      } else {
        material.emission.contents = NSColor.black
      }
    }

    // This queue has no run loop to commit SceneKit's implicit transaction.
    SCNTransaction.flush()

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = multisample
    pass.colorAttachments[0].resolveTexture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .multisampleResolve
    pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    pass.depthAttachment.texture = depth
    pass.depthAttachment.loadAction = .clear
    pass.depthAttachment.storeAction = .dontCare
    renderer.render(
      atTime: CACurrentMediaTime(), viewport: CGRect(x: 0, y: 0, width: w, height: h),
      commandBuffer: commandBuffer, passDescriptor: pass)
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()
    _ = keep
    lock.lock()
    latest = out
    lock.unlock()
    onFrame?()
    if moving {
      queue.asyncAfter(deadline: .now() + 1.0 / 60) { [weak self] in self?.setNeedsRender() }
    }
  }

  // MARK: Hit testing (render queue)

  /// The screen under view point ([x], [y]) and the point on it, (0, 0) at
  /// its top-left as the screen is seen. With [panel], only that screen,
  /// its plane extended (a drag that slides off it).
  private func hit(x: Double, y: Double, panel only: DuoPanel? = nil) -> (DuoPanel, Double, Double)? {
    let (w, h) = size
    guard w > 0, h > 0 else { return nil }
    let aspect = Double(w) / Double(h)
    let tanHalf = tan(15 * Double.pi / 180)
    let b = basis
    let ray = simd_normalize(
      b.forward + (2 * x - 1) * tanHalf * aspect * b.right + (1 - 2 * y) * tanHalf * b.up)
    let theta = (180 - angle) * .pi / 180
    var best: (Double, DuoPanel, Double, Double)?
    func consider(_ t: Double?, _ panel: DuoPanel, _ u: Double, _ v: Double, inside: Bool) {
      guard let t, t > 0, inside || only == panel, only == nil || only == panel else { return }
      if best == nil || t < best!.0 { best = (t, panel, u, v) }
    }
    // Plane y = [planeY] facing [side] (+1 up, -1 down) in a frame where
    // the ray starts at [o] going [d].
    func plane(_ o: SIMD3<Double>, _ d: SIMD3<Double>, _ planeY: Double, _ side: Double)
      -> SIMD3<Double>?
    {
      guard d.y * side < 0 else { return nil }
      let t = (planeY - o.y) / d.y
      return t > 0 ? o + d * t : nil
    }
    let i = Self.inner
    // Inner screen, left half: fixed.
    if let p = plane(b.eye, ray, i.y, 1) {
      let u = (p.x - i.x) / i.width, v = (p.z - i.z) / i.height
      consider(simd_length(p - b.eye), .inner, u, v, inside: u >= 0 && u <= 0.5 && v >= 0 && v <= 1)
    }
    // Right half: undo its fold, then the same plane.
    func unfold(_ v: SIMD3<Double>, point: Bool) -> SIMD3<Double> {
      let y = point ? v.y - Self.hingeY : v.y
      let r = SIMD3(v.x * cos(-theta) - y * sin(-theta), v.x * sin(-theta) + y * cos(-theta), v.z)
      return point ? r + SIMD3(0, Self.hingeY, 0) : r
    }
    let o = unfold(b.eye, point: true), d = unfold(ray, point: false)
    if let p = plane(o, d, i.y, 1) {
      let u = (p.x - i.x) / i.width, v = (p.z - i.z) / i.height
      consider(simd_length(p - o), .inner, u, v, inside: u >= 0.5 && u <= 1 && v >= 0 && v <= 1)
    }
    let s = Self.outer
    if let p = plane(b.eye, ray, s.y, -1) {
      // Seen from the back: left-right mirrored in model x.
      let u = (s.x + s.width - p.x) / s.width, v = (p.z - s.z) / s.height
      consider(simd_length(p - b.eye), .outer, u, v, inside: u >= 0 && u <= 1 && v >= 0 && v <= 1)
    }
    return best.map { ($0.1, $0.2, $0.3) }
  }
}
