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
  private var fitted: (display: CGDirectDisplayID, original: CGDisplayMode, applied: CGDisplayMode)?
  private var lastFit = -Double.infinity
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
  func fit(_ id: UUID, _ device: String, to size: CGSize?) -> Fields {
    guard owner == id, acceptsInput(from: device)
    else { return ["error": "Wait for Screen View to connect."] }
    lastRead = now
    let screen = display
    guard let size else {
      guard restoreDisplay() else { return ["error": "Couldn’t restore the Mac’s display. Try again."] }
      begin(screen)
      return ["fitActive": false, "message": "Mac display restored."]
    }
    guard now - lastFit >= 1 else { return ["error": "Wait a moment before scaling again."] }
    lastFit = now
    guard fitted == nil, CGDisplayIsInMirrorSet(screen) == 0, CGDisplayRotation(screen) == 0,
      let original = CGDisplayCopyDisplayMode(screen)
    else { return ["fitActive": fitted != nil, "message": "Showing the whole display at its current size."] }
    let modes = (CGDisplayCopyAllDisplayModes(screen, nil) as? [CGDisplayMode] ?? []).filter {
      $0.isUsableForDesktopGUI() && $0.width >= 800 && $0.height >= 600 &&
        abs($0.refreshRate - original.refreshRate) < 0.1
    }
    guard let best = modes.min(by: { DisplayFit.score($0, size) < DisplayFit.score($1, size) }),
      DisplayFit.score(best, size) + 0.08 < DisplayFit.score(original, size)
    else { return ["fitActive": false, "message": "Already using the closest Mac display size."] }
    // This Core Graphics change lasts for this process only, including if it crashes.
    guard CGDisplaySetDisplayMode(screen, best, nil) == .success
    else { return ["error": "macOS couldn’t scale this display."] }
    fitted = (screen, original, best)
    begin(screen)
    return ["fitActive": true, "message": "Mac display scaled to fit."]
  }

  private func restoreDisplay() -> Bool {
    guard let fitted else { return true }
    // Respect a local change made after the remote changed modes.
    if isShowing(fitted.applied, on: fitted.display) {
      guard CGDisplaySetDisplayMode(fitted.display, fitted.original, nil) == .success else { return false }
    }
    self.fitted = nil
    return true
  }
  private func isShowing(_ mode: CGDisplayMode, on screen: CGDirectDisplayID) -> Bool {
    guard let current = CGDisplayCopyDisplayMode(screen) else { return false }
    return current.ioDisplayModeID == mode.ioDisplayModeID && current.width == mode.width &&
      current.height == mode.height && current.pixelWidth == mode.pixelWidth && current.pixelHeight == mode.pixelHeight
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
    var state: Fields = ["display": display, "width": bounds.width, "height": bounds.height, "fitActive": fitted != nil]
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
    if display != next {
      if restoreDisplay() { begin(next) }
    } else if let fitted, !isShowing(fitted.applied, on: display) {
      self.fitted = nil
      begin(display)
    }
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
    _ = restoreDisplay()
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
    if !restoreDisplay() {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
        guard let self, self.owner == nil else { return }
        _ = self.restoreDisplay()
      }
    }
    changed(nil)
  }
}

enum DisplayFit {
  // Favor the visible aspect first, then a logical desktop size close to the
  // viewer. A HiDPI mode keeps text crisp at that smaller logical size.
  static func score(_ mode: CGDisplayMode, _ viewport: CGSize) -> Double {
    score(width: mode.width, height: mode.height, retina: mode.pixelWidth > mode.width, viewport)
  }
  static func score(width: Int, height: Int, retina: Bool, _ viewport: CGSize) -> Double {
    let x = Double(width) / Double(viewport.width)
    let y = Double(height) / Double(viewport.height)
    return 3 * abs(log(x / y)) + abs(log(x / 1.12)) + (retina ? 0 : 0.12)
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
