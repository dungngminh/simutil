// Packed RGB888 frames that another process writes into a file we map (the
// Android emulator's gRPC MMAP transport), converted to BGRA for a texture.

import Accelerate
import CoreVideo
import Foundation
import Metal

/// A shared frame file plus the latest converted frame.
final class SharedFrames: NSObject {
  private let queue = DispatchQueue(label: "simutil.frames", qos: .userInteractive)
  /// Guards `latest`, `fresh`, `shown` and `queued`; held only for swaps.
  private let lock = NSLock()
  private var latest: CVPixelBuffer?
  private var fresh = false
  private var shown = 0
  private var queued: (Int, Int)?
  // Queue only.
  private var file: (path: String, map: UnsafeMutableRawPointer, capacity: Int)?
  /// The mapped file as a Metal buffer, for the GPU conversion.
  private var fileBuffer: MTLBuffer?
  /// Textures over the pool's buffers, by surface id.
  private var textures: [IOSurfaceID: MTLTexture] = [:]
  private var pool: CVPixelBufferPool?
  private var poolSize = (0, 0)

  /// Called on the frame queue after each converted frame.
  var onFrame: (() -> Void)?

  /// Frames handed to the texture so far.
  var framesShown: Int {
    lock.lock()
    defer { lock.unlock() }
    return shown
  }

  @objc func copyPixelBuffer() -> Unmanaged<CVPixelBuffer>? {
    lock.lock()
    defer { lock.unlock() }
    if fresh {
      fresh = false
      shown += 1
    }
    return latest.map { Unmanaged.passRetained($0) }
  }

  /// Replaces the shared file with a new owner-only one of `capacity` bytes;
  /// returns its path, or nil when it cannot be created. The writer must move
  /// to the new path: the old file is unmapped and deleted.
  func resize(_ capacity: Int) -> String? {
    queue.sync {
      unmap()
      let path = NSTemporaryDirectory() + "simutil-frames-\(UUID().uuidString)"
      let fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0o600)
      guard fd >= 0 else { return nil }
      defer { close(fd) }
      // Whole pages, so Metal can use the mapping as it is.
      let page = Int(getpagesize())
      let capacity = (capacity + page - 1) / page * page
      guard ftruncate(fd, off_t(capacity)) == 0,
        let map = mmap(nil, capacity, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0), map != MAP_FAILED
      else {
        unlink(path)
        return nil
      }
      file = (path, map, capacity)
      fileBuffer = Self.gpu?.makeBuffer(
        bytesNoCopy: map, length: capacity, options: .storageModeShared, deallocator: nil)
      return path
    }
  }

  /// A new `width`x`height` frame is in the file. Frames arriving while one
  /// is converted collapse into one: the file only holds the newest anyway.
  func present(width: Int, height: Int) {
    guard width > 0, height > 0 else { return }
    lock.lock()
    let busy = queued != nil
    queued = (width, height)
    lock.unlock()
    if busy { return }
    queue.async { [self] in
      lock.lock()
      let size = queued
      queued = nil
      lock.unlock()
      if let (width, height) = size, let buffer = convert(width, height) {
        lock.lock()
        latest = buffer
        fresh = true
        lock.unlock()
        onFrame?()
      }
    }
  }

  func stop() {
    queue.sync {
      unmap()
      onFrame = nil
    }
  }

  private func unmap() {
    fileBuffer = nil
    textures.removeAll()
    guard let file else { return }
    munmap(file.map, file.capacity)
    unlink(file.path)
    self.file = nil
  }

  private func convert(_ width: Int, _ height: Int) -> CVPixelBuffer? {
    guard let file, width * height * 3 <= file.capacity else { return nil }
    if pool == nil || poolSize != (width, height) {
      pool = nil
      poolSize = (width, height)
      let attributes: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        kCVPixelBufferMetalCompatibilityKey as String: true,
      ]
      CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
      textures.removeAll()
    }
    guard let pool else { return nil }
    var out: CVPixelBuffer?
    CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
    guard let out else { return nil }
    if gpuConvert(width, height, into: out) { return out }
    CVPixelBufferLockBaseAddress(out, [])
    defer { CVPixelBufferUnlockBaseAddress(out, []) }
    var src = vImage_Buffer(
      data: file.map, height: vImagePixelCount(height), width: vImagePixelCount(width),
      rowBytes: width * 3)
    var dst = vImage_Buffer(
      data: CVPixelBufferGetBaseAddress(out), height: vImagePixelCount(height),
      width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRow(out))
    // ponytail: the writer may already be filling the next frame, so a fast
    // scroll can tear; double-buffering needs one file per frame upstream.
    let error = vImageConvert_RGB888toBGRA8888(
      &src, nil, 255, &dst, false, vImage_Flags(kvImageNoFlags))
    return error == kvImageNoError ? out : nil
  }

  private static let gpu = MTLCreateSystemDefaultDevice()
  private static let commands = gpu?.makeCommandQueue()
  private static let pipeline: MTLComputePipelineState? = {
    let source = """
      #include <metal_stdlib>
      using namespace metal;
      kernel void rgb_to_bgra(device const uchar *src [[buffer(0)]],
                              constant uint &width [[buffer(1)]],
                              texture2d<half, access::write> dst [[texture(0)]],
                              uint2 p [[thread_position_in_grid]]) {
        if (p.x >= dst.get_width() || p.y >= dst.get_height()) return;
        uint i = (p.y * width + p.x) * 3;
        dst.write(half4(src[i], src[i + 1], src[i + 2], 255) / 255.0h, p);
      }
      """
    guard let gpu, let library = try? gpu.makeLibrary(source: source, options: nil),
      let function = library.makeFunction(name: "rgb_to_bgra")
    else { return nil }
    return try? gpu.makeComputePipelineState(function: function)
  }()

  /// Converts the frame on the GPU, reading the shared file in place: the
  /// CPU conversion is a full pass over every frame. False when Metal is
  /// unavailable; the caller then converts on the CPU.
  private func gpuConvert(_ width: Int, _ height: Int, into out: CVPixelBuffer) -> Bool {
    guard let gpu = Self.gpu, let pipeline = Self.pipeline, let fileBuffer,
      let surface = CVPixelBufferGetIOSurface(out)?.takeUnretainedValue()
    else { return false }
    let id = IOSurfaceGetID(surface)
    if textures[id] == nil {
      // ponytail: the pool keeps a handful of buffers; start over if it
      // churned.
      if textures.count >= 8 { textures.removeAll() }
      let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
      desc.usage = [.shaderWrite]
      textures[id] = gpu.makeTexture(descriptor: desc, iosurface: surface, plane: 0)
    }
    guard let texture = textures[id], let buffer = Self.commands?.makeCommandBuffer(),
      let encoder = buffer.makeComputeCommandEncoder()
    else { return false }
    var w = UInt32(width)
    encoder.setComputePipelineState(pipeline)
    encoder.setBuffer(fileBuffer, offset: 0, index: 0)
    encoder.setBytes(&w, length: 4, index: 1)
    encoder.setTexture(texture, index: 0)
    encoder.dispatchThreads(
      MTLSize(width: width, height: height, depth: 1),
      threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
    encoder.endEncoding()
    buffer.commit()
    buffer.waitUntilCompleted()
    return buffer.status == .completed
  }
}
