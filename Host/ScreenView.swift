import AppKit
import CoreImage
import ScreenCaptureKit
import os

// Capture only after a granted device asks for a frame. All session state and
// authorization are main-queue confined. The output queue owns the encoder.
final class ScreenView {
  private var owner: UUID?
  private(set) var phone: String?
  private var stream: SCStream?
  private var output: DisplayOutput?
  private var generation = UUID()
  private var display: CGDirectDisplayID = 0
  private var latest: Data?
  private var failure: String?
  private var lastRead = 0.0
  private var started = 0.0
  private var delivered = false
  private var quality = ScreenQuality.normal
  private var separateCursor = false
  private var timer: Timer?
  var changed: (String?) -> Void = { _ in }
  var allowed: (String) -> Bool = { _ in false }
  private var now: Double { ProcessInfo.processInfo.systemUptime }

  static func authorize() -> Bool {
    // The Mac user initiates this. Pairing and remote requests never prompt.
    CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
  }

  func acceptsInput(from device: String) -> Bool {
    phone == device && delivered && failure == nil && now - lastRead < 2.5 && allowed(device)
  }
  func read(_ id: UUID, _ device: String, quality: ScreenQuality = .normal, separateCursor: Bool = false) -> Data {
    guard owner == nil || (id == owner && phone == device) else { return json(["error": "busy"]) }
    guard allowed(device) else {
      end(id)
      return json(["error": "blocked"])
    }
    if self.quality != quality {
      self.quality = quality
      output?.setQuality(quality)
    }
    if owner == nil {
      guard CGPreflightScreenCaptureAccess() else { return json(["error": "permission"]) }
      owner = id
      phone = device
      self.separateCursor = separateCursor
      changed(device)
      begin(displayAtPointer())
      timer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
        self?.check()
      }
    }
    lastRead = now
    if let failure { return json(["error": failure]) }
    if let frame = latest {
      latest = nil
      delivered = true
      if self.separateCursor, let cursor = cursor(at: CGEvent(source: nil)?.location) {
        return Self.frameEnvelope(cursor, frame)
      }
      return frame
    }
    var status: Fields = [delivered ? "unchanged" : "waiting": true]
    if delivered && self.separateCursor { status["cursor"] = cursor(at: CGEvent(source: nil)?.location) }
    return json(status)
  }

  // Coordinates and dimensions are in desktop points, independent of JPEG quality.
  func cursor(at point: CGPoint?) -> Fields? {
    guard separateCursor, display != 0 else { return nil }
    let bounds = CGDisplayBounds(display)
    var state: Fields = ["display": display, "width": bounds.width, "height": bounds.height]
    if let point, bounds.contains(point) {
      state["x"] = point.x - bounds.minX
      state["y"] = point.y - bounds.minY
    }
    return state
  }

  // A legacy client still receives a bare JPEG. The new frame format keeps
  // cursor coordinates tied to a specific display even when displays change.
  static func frameEnvelope(_ cursor: Fields, _ jpeg: Data) -> Data {
    let header = json(cursor)
    return Data([0, 67, UInt8(header.count >> 8), UInt8(header.count & 255)]) + header + jpeg
  }

  private func displayAtPointer() -> CGDirectDisplayID {
    var screen = CGMainDisplayID()
    var count: UInt32 = 0
    if let point = CGEvent(source: nil)?.location,
      CGGetDisplaysWithPoint(point, 1, &screen, &count) == .success, count > 0
    {
      return screen
    }
    return CGMainDisplayID()
  }

  private func check() {
    guard let phone, now - lastRead < 2.5, allowed(phone) else { return stop() }
    if failure != nil { return }
    if !delivered && latest == nil && now - started > 7 { return fail("unavailable") }
    let next = displayAtPointer()
    if display != next { begin(next) }
  }

  private func begin(_ screen: CGDirectDisplayID) {
    releaseDisplay()
    started = now
    display = screen
    let token = generation
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) {
      [weak self] content, error in
      DispatchQueue.main.async {
        guard let self, self.generation == token else { return }
        guard let target = content?.displays.first(where: { $0.displayID == screen }),
          target.width > 0, target.height > 0
        else { return self.fail(CGPreflightScreenCaptureAccess() ? "unavailable" : "permission") }
        let filter = SCContentFilter(display: target, excludingWindows: [])
        let config = SCStreamConfiguration()
        let scale = min(1.0, 1440 / Double(max(target.width, target.height)))
        config.width = max(2, Int(Double(target.width) * scale) & ~1)
        config.height = max(2, Int(Double(target.height) * scale) & ~1)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 20)
        config.queueDepth = 3
        config.showsCursor = !self.separateCursor
        config.capturesAudio = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let output = DisplayOutput(quality: self.quality) { [weak self] frame in
          guard let self, self.generation == token else { return }
          guard let frame else { return self.fail("unavailable") }
          self.latest = frame
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        do {
          try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        } catch { return self.fail("unavailable") }
        self.output = output
        self.stream = stream
        stream.startCapture { [weak self, weak stream] error in
          DispatchQueue.main.async {
            guard let self, self.generation == token else {
              if error == nil { stream?.stopCapture(completionHandler: nil) }
              return
            }
            if error != nil { self.fail("unavailable") }
          }
        }
      }
    }
  }

  private func fail(_ reason: String) {
    failure = reason
    releaseDisplay()
    changed(nil)
  }
  private func releaseDisplay() {
    generation = UUID()
    latest = nil
    delivered = false
    stream?.stopCapture(completionHandler: nil)
    stream = nil
    output = nil
  }
  func end(_ id: UUID) {
    if id == owner { stop() }
  }
  func stop() {
    guard owner != nil else { return }
    timer?.invalidate()
    timer = nil
    owner = nil
    phone = nil
    failure = nil
    releaseDisplay()
    changed(nil)
  }
}

// No file output, audio or unbounded frame queue. The next pull gets the
// newest completed frame and never waits on a screen change or JPEG encode.
final class ScreenEncoder {
  private let context = CIContext(options: [.cacheIntermediates: false])
  private let space = CGColorSpace(name: CGColorSpace.sRGB)!

  func jpeg(_ image: CIImage, quality: ScreenQuality = .normal) -> Data? {
    let limit: CGFloat = quality == .voice ? 720 : quality == .away ? 960 : 1440
    let compression = quality == .normal ? 0.72 : quality == .away ? 0.62 : 0.55
    let scale = min(1, limit / max(image.extent.width, image.extent.height))
    let picture = scale < 1 ? image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : image
    return context.jpegRepresentation(
      of: picture, colorSpace: space,
      options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: compression])
  }
}

private final class DisplayOutput: NSObject, SCStreamDelegate, SCStreamOutput {
  let queue = DispatchQueue(label: "app.aircontrol.local.screen", qos: .userInitiated)
  private let encoder = ScreenEncoder()
  private let deliver: (Data?) -> Void
  private let quality: OSAllocatedUnfairLock<ScreenQuality>

  init(quality: ScreenQuality, deliver: @escaping (Data?) -> Void) {
    self.quality = OSAllocatedUnfairLock(initialState: quality)
    self.deliver = deliver
  }

  func setQuality(_ next: ScreenQuality) { quality.withLock { $0 = next } }
  func stream(_ stream: SCStream, didStopWithError error: Error) {
    DispatchQueue.main.async { self.deliver(nil) }
  }
  func stream(
    _ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType
  ) {
    guard type == .screen, sample.isValid,
      let items = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
        as? [[SCStreamFrameInfo: Any]], let status = items.first?[.status] as? Int
    else { return }
    if status == SCFrameStatus.idle.rawValue || status == SCFrameStatus.started.rawValue { return }
    guard status == SCFrameStatus.complete.rawValue, let pixels = sample.imageBuffer else {
      DispatchQueue.main.async { self.deliver(nil) }
      return
    }
    autoreleasepool {
      let jpeg = encoder.jpeg(CIImage(cvPixelBuffer: pixels), quality: quality.withLock { $0 })
      DispatchQueue.main.async { self.deliver(jpeg) }
    }
  }
}
