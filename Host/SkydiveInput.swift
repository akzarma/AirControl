import AppKit
import ApplicationServices
import CoreAudio

// Skydive listens across apps. There is no focused field or keystroke to
// track. Wait for the actual input client before forwarding any phone PCM.
struct SkydiveRoute {
  static let uid = "app.aircontrol.skydive.input.v1"
  struct Listeners {
    var skydive = false
    var onPhone = false
    var other = false
    var checkingVoice = false
    var tracksDefault = false
    var isDefault: Bool?
  }
  let installed: () -> Bool
  let current: () -> String?
  let select: (String) throws -> Void
  let running: () -> Bool
  let listeners: () -> Listeners?
  let send: (Data) -> Bool
  let remember: (String?) -> Void
}

// The HAL accepts only eight blocks and returns success even if full. A
// network burst must never become a burst of property writes. Keep enough
// audio here for 130 ms of jitter and just ~50 ms in the device. Playback
// runs independently of the UI, screen encoder and listener checks.
private final class SkydivePlayout {
  private let clock = DispatchQueue(label: "app.aircontrol.skydive.playout", qos: .userInteractive)
  private let lock = NSLock()
  private let send: (Data) -> Bool
  private let driverLead = 5
  // Only hold the lock for queue bookkeeping. A Core Audio property write can
  // block, especially while ReplayKit changes streams.
  private var blocks = [Data]()
  private var generation = 0
  private var priming = false
  private var failed = false
  private var overflowed = false
  // Playback timer state belongs to the driver queue.
  private var timer: DispatchSourceTimer?
  private var due = 0

  init(send: @escaping (Data) -> Bool) { self.send = send }

  func append(_ block: Data) -> Bool {
    lock.withLock {
      guard !failed else { return false }
      if blocks.count >= 30 {
        blocks.removeFirst(blocks.count - 20)
        overflowed = true
      }
      blocks.append(block)
      if blocks.count >= 14 { schedulePrime() }
      return true
    }
  }

  // Called with the lock held. The host never waits for the driver queue.
  private func schedulePrime() {
    guard !priming, !blocks.isEmpty, !failed else { return }
    priming = true
    let token = generation
    clock.async { [weak self] in self?.prime(token) }
  }

  private func deliver(_ token: Int) {
    while due > 0 {
      let next = lock.withLock { () -> Data? in
        guard token == generation, !failed, !blocks.isEmpty else { return nil }
        return blocks.removeFirst()
      }
      guard let next else { return }
      guard send(next) else {
        lock.withLock { if token == generation { failed = true } }
        return
      }
      due -= 1
    }
  }

  private func prime(_ token: Int) {
    guard lock.withLock({ token == generation && !failed }) else { return }
    due = driverLead
    deliver(token)
    let source = DispatchSource.makeTimerSource(flags: .strict, queue: clock)
    source.schedule(deadline: .now() + VoicePCM.duration, repeating: VoicePCM.duration,
      leeway: .milliseconds(1))
    source.setEventHandler { [weak self] in
      guard let self, let timer = self.timer else { return }
      self.due = min(self.driverLead, self.due + Int(timer.data))
      self.deliver(token)
    }
    timer = source
    source.resume()
  }

  func takeOverflow() -> Bool {
    lock.withLock {
      let skipped = overflowed
      overflowed = false
      return skipped
    }
  }

  func finishDelay() -> Double {
    lock.withLock {
      schedulePrime()
      return Double(blocks.count) * VoicePCM.duration + 0.09
    }
  }

  func cancel() {
    lock.withLock {
      generation += 1
      priming = false
      blocks.removeAll()
      failed = false
      overflowed = false
      // Serialize the flush after any in-progress write and before the next
      // session's first write. Late callbacks cannot dequeue newer audio.
      clock.async { [self] in
        timer?.cancel()
        timer = nil
        due = 0
        _ = send(Data())
      }
    }
  }
}

final class SkydiveInput: MicrophoneSink {
  struct Issue: LocalizedError {
    let errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
  }
  private let route: SkydiveRoute
  private var previous: String?
  private var started = false
  private var selected = false
  private let playout: SkydivePlayout
  init(_ route: SkydiveRoute) {
    self.route = route
    playout = SkydivePlayout(send: route.send)
  }

  func start() throws {
    guard route.installed() else { throw Issue("Check Skydive mic in AirControl → Voice on your Mac.") }
    guard route.running() else {
      throw Issue("Open Skydive in ChatGPT and switch to Voice on your Mac.")
    }
    guard let readers = route.listeners() else {
      throw Issue("Checking Skydive’s microphone. Tap to try again.")
    }
    if !readers.skydive && !readers.checkingVoice {
      throw Issue("Skydive is open. Turn on Voice in its composer on your Mac.")
    }
    guard !readers.other else { throw Issue("Another app is using the Mac microphone. Close it and try again.") }
    started = true
    selected = false
    if readers.skydive {
      do { try selectPhoneInput() }
      catch { started = false; throw error }
    }
  }
  private func selectPhoneInput() throws {
    guard let prior = route.current() else { throw Issue("Check Sound → Input on your Mac.") }
    if prior != SkydiveRoute.uid {
      previous = prior
      route.remember(prior)
      do { try route.select(SkydiveRoute.uid) }
      catch {
        Self.restore(prior, route: route)
        previous = nil
        throw Issue("Couldn’t switch the Mac input to AirControl Skydive Mic.")
      }
    }
    selected = true
  }
  var receiving: Bool { readerState == .ready }
  var readerState: VoiceReaderState {
    guard started, route.running() else { return .stopped }
    guard let readers = route.listeners() else { return .waiting }
    if readers.other { return .stopped }
    if selected {
      let onDefault = readers.tracksDefault ? readers.isDefault : route.current().map { $0 == SkydiveRoute.uid }
      guard let onDefault else { return .waiting }
      guard onDefault else { return .stopped }
    }
    if !selected && readers.skydive {
      do { try selectPhoneInput() }
      catch { return .stopped }
      return .waiting
    }
    return selected && readers.skydive && readers.onPhone ? .ready : .waiting
  }
  func discardPendingAudio() {
    playout.cancel()
  }
  func write(_ data: Data) -> Bool {
    started && data.count == VoicePCM.byteCount && playout.append(data)
  }
  func takeAudioGap() -> Bool { playout.takeOverflow() }
  func finishDelay() -> Double { playout.finishDelay() }
  func stop() {
    guard started else { return }
    started = false
    if selected { discardPendingAudio() }
    selected = false
    if let previous {
      Self.restore(previous, route: route)
      self.previous = nil
    }
  }
  // A physical device or user selection made mid-stream takes priority.
  static func restore(_ previous: String, route: SkydiveRoute) {
    guard let selected = route.current() else { return }
    if selected == SkydiveRoute.uid {
      do { try route.select(previous) } catch { return }
    }
    route.remember(nil)
  }
  deinit { stop() }
}

@available(macOS 15.0, *)
enum SkydiveAudio {
  enum DriverState {
    case missing, restart, unavailable, ready

    var instructions: String {
      switch self {
      case .missing: return "Install the virtual microphone once."
      case .restart: return "Microphone installed. Restart your Mac to load it."
      case .unavailable: return "macOS loaded the microphone, but it isn’t available for Skydive."
      case .ready: return "Enable Skydive mic for your phone in Saved Devices. Open Skydive in ChatGPT and choose Voice."
      }
    }
  }

  private static let app = "com.openai.sky.dive"
  private static let helper = "com.openai.sky.dive.agent"
  private static let replay = "com.apple.replayd"
  private static let key = "skydivePreviousInput"
  private static let system = AudioHardwareSystem.shared
  // Session menus are advisory and may stop responding while Skydive is busy.
  // Query them off the host queue and distinguish an explicit stop from a
  // failed query. Main-thread callers continue to check the actual HAL reader.
  private static let menuQueue = DispatchQueue(label: "app.aircontrol.skydive.menu")
  private static let readerQueue = DispatchQueue(label: "app.aircontrol.skydive.readers")
  private struct ReaderSnapshot {
    let sampled: TimeInterval
    let names: [String]
    let onPhone: Bool
    let onDefault: Bool?
  }
  private static var readerSnapshot: ReaderSnapshot?
  private static var readerPending = false
  private static var readerAttempt = -Double.infinity
  private static var menuPending = false
  private static var menuAttempt: (pid: pid_t, time: TimeInterval)?
  private static var menuConfirmation: (pid: pid_t, time: TimeInterval, enabled: Bool)?
  private static var input: AudioHardwareDevice? { try? system.device(forUID: SkydiveRoute.uid) }
  private static var feed: AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector: 0x61637631, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0) // acv1
  }
  static var driverState: DriverState {
    guard let device = input else {
      // Installer can finish while Core Audio still has its old device list.
      // Check the payload rather than the receipt, which survives removal.
      let executable = "/Library/Audio/Plug-Ins/HAL/AirControlMic.driver/Contents/MacOS/AirControlMic"
      return FileManager.default.isExecutableFile(atPath: executable) ? .restart : .missing
    }
    var property = feed
    guard (try? device.canBeDefaultInputDevice) == true,
      AudioObjectHasProperty(device.id, &property) else { return .unavailable }
    return .ready
  }
  static var remoteState: String {
    switch driverState {
    case .missing: return "install"
    case .restart: return "restart"
    case .unavailable: return "unavailable"
    case .ready: return running ? "ready" : "open"
    }
  }
  static var running: Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: app).isEmpty
  }
  // ScreenCaptureKit can run the actual microphone stream in ReplayKit.
  // ReplayKit alone is ambiguous, so require Skydive's enabled Stop Voice
  // command as well. Reading the menu doesn't open it or trigger the command.
  private static func voiceMenuActive() -> Bool? {
    guard let skydive = NSRunningApplication.runningApplications(withBundleIdentifier: app).first
    else { return false }
    let pid = skydive.processIdentifier
    let now = ProcessInfo.processInfo.systemUptime
    if !menuPending && (menuAttempt?.pid != pid || now - (menuAttempt?.time ?? 0) >= 0.35) {
      menuPending = true
      menuAttempt = (pid, now)
      menuQueue.async {
        let result = readVoiceMenu(pid)
        DispatchQueue.main.async {
          menuPending = false
          if let result { menuConfirmation = (pid, ProcessInfo.processInfo.systemUptime, result) }
        }
      }
    }
    guard let confirmed = menuConfirmation, confirmed.pid == pid,
      now - confirmed.time <= (confirmed.enabled ? 1.5 : 0.45)
    else { return nil }
    return confirmed.enabled
  }

  private static func readVoiceMenu(_ pid: pid_t) -> Bool? {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.12)
    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
      var result: CFTypeRef?
      return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
    }
    func children(_ element: AXUIElement) -> [AXUIElement] {
      attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    guard let raw = attribute(root, kAXMenuBarAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID(),
      let session = children(raw as! AXUIElement).first(where: {
        attribute($0, kAXTitleAttribute) as? String == "Session"
      })
    else { return nil }
    let commands = children(session).flatMap(children)
    for command in commands {
      guard let title = attribute(command, kAXTitleAttribute) as? String else { continue }
      if title == "Stop Voice", attribute(command, kAXEnabledAttribute) as? Bool == true { return true }
      if title == "Start Voice", attribute(command, kAXEnabledAttribute) as? Bool == true { return false }
    }
    return nil
  }

  static func inputListeners(_ names: [String], voiceActive: () -> Bool?,
    reading: () -> Bool) -> SkydiveRoute.Listeners {
    let singleProxy = names.filter { $0 == replay }.count == 1
    let voice = singleProxy ? voiceActive() : false
    var result = SkydiveRoute.Listeners()
    result.skydive = (singleProxy && voice == true) || names.contains { $0 == app || $0 == helper }
    result.checkingVoice = singleProxy && voice == nil
    result.other = names.contains { $0 != app && $0 != helper && !($0 == replay && singleProxy && voice != false) }
    result.onPhone = result.skydive && !result.other && reading()
    return result
  }
  private static func listeners() -> SkydiveRoute.Listeners? {
    let now = ProcessInfo.processInfo.systemUptime
    if !readerPending && now - readerAttempt >= 0.10 {
      readerPending = true
      readerAttempt = now
      readerQueue.async {
        let snapshot = readInputs()
        DispatchQueue.main.async {
          readerPending = false
          readerSnapshot = snapshot
        }
      }
    }
    guard let snapshot = readerSnapshot, now - snapshot.sampled <= 0.40 else {
      return .init(checkingVoice: true, tracksDefault: true)
    }
    var readers = inputListeners(snapshot.names, voiceActive: voiceMenuActive, reading: { snapshot.onPhone })
    readers.tracksDefault = true
    readers.isDefault = snapshot.onDefault
    return readers
  }

  private static func readInputs() -> ReaderSnapshot? {
    let sampled = ProcessInfo.processInfo.systemUptime
    guard let clients = try? system.processes, let id = input?.id else { return nil }
    let names = clients.filter { (try? $0.isRunningInput) == true }.map { process in
      let running = (try? process.pid).flatMap { NSRunningApplication(processIdentifier: $0) }
      return running?.bundleIdentifier ?? (try? process.bundleID) ?? ""
    }
    return ReaderSnapshot(sampled: sampled, names: names, onPhone: hasInputReader(id),
      onDefault: (try? system.defaultInputDevice?.uid).map { $0 == SkydiveRoute.uid })
  }
  static var route: SkydiveRoute {
    SkydiveRoute(
      installed: { driverState == .ready }, current: { try? system.defaultInputDevice?.uid },
      select: { uid in
        guard let device = try system.device(forUID: uid), try device.canBeDefaultInputDevice else {
          throw SkydiveInput.Issue("Microphone unavailable.")
        }
        try system.setDefaultInputDevice(device)
      },
      running: { running }, listeners: listeners,
      send: { data in
        guard let device = input else { return false }
        var address = feed
        let packet: CFPropertyList = data as CFData
        return withUnsafePointer(to: packet) {
          AudioObjectSetPropertyData(device.id, &address, 0, nil,
            UInt32(MemoryLayout<CFPropertyList>.size), $0) == noErr
        }
      },
      remember: { UserDefaults.standard.set($0, forKey: key) })
  }
  static func recoverInput() {
    if let prior = UserDefaults.standard.string(forKey: key) {
      SkydiveInput.restore(prior, route: route)
    }
  }
}
