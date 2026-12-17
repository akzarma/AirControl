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
  private let send: (Data) -> Bool
  private let driverLead = 5
  private var blocks = [Data]()
  private var timer: DispatchSourceTimer?
  private var due = 0
  private var failed = false
  private var overflowed = false

  init(send: @escaping (Data) -> Bool) { self.send = send }

  func append(_ block: Data) -> Bool {
    clock.sync {
      guard !failed else { return false }
      // Keep the newest speech when a delayed network burst fills the queue.
      // Restarting the input would lose much more than these stale frames.
      if blocks.count >= 30 {
        blocks.removeFirst(blocks.count - 20)
        overflowed = true
      }
      blocks.append(block)
      if timer != nil { deliver() } else if blocks.count >= 14 { prime() }
      return !failed
    }
  }

  // Refill any slots that came due during a late packet. Without this,
  // one delayed burst permanently consumes the driver's safety margin.
  private func deliver() {
    while due > 0 && !blocks.isEmpty {
      guard send(blocks.removeFirst()) else { failed = true; return }
      due -= 1
    }
  }

  private func prime() {
    guard timer == nil, !blocks.isEmpty, !failed else { return }
    due = driverLead
    deliver()
    guard !failed else { return }
    let source = DispatchSource.makeTimerSource(flags: .strict, queue: clock)
    source.schedule(deadline: .now() + VoicePCM.duration, repeating: VoicePCM.duration,
      leeway: .milliseconds(1))
    source.setEventHandler { [weak self] in
      guard let self, let timer = self.timer, !self.failed else { return }
      self.due = min(self.driverLead, self.due + Int(timer.data))
      self.deliver()
    }
    timer = source
    source.resume()
  }

  func takeOverflow() -> Bool {
    clock.sync {
      let skipped = overflowed
      overflowed = false
      return skipped
    }
  }

  func finishDelay() -> Double {
    clock.sync {
      prime() // Also play short utterances that hadn't reached the prefill.
      return Double(blocks.count) * VoicePCM.duration + 0.09
    }
  }

  func cancel() {
    clock.sync {
      timer?.cancel()
      timer = nil
      due = 0
      blocks.removeAll()
      failed = false
      overflowed = false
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
    guard route.send(Data()) else { throw Issue("Check the Skydive mic installation on your Mac.") }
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
    if selected {
      guard let current = route.current() else { return .waiting }
      guard current == SkydiveRoute.uid else { return .stopped }
    }
    guard let readers = route.listeners() else { return .waiting }
    if readers.other { return .stopped }
    if !selected && readers.skydive {
      do { try selectPhoneInput() }
      catch { return .stopped }
      return .waiting
    }
    return selected && readers.skydive && readers.onPhone ? .ready : .waiting
  }
  func discardPendingAudio() {
    playout.cancel()
    _ = route.send(Data())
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
    guard let clients = try? system.processes, let id = input?.id else { return nil }
    let names = clients.filter { (try? $0.isRunningInput) == true }.map { process in
      let running = (try? process.pid).flatMap { NSRunningApplication(processIdentifier: $0) }
      return running?.bundleIdentifier ?? (try? process.bundleID) ?? ""
    }
    return inputListeners(names, voiceActive: voiceMenuActive, reading: { hasInputReader(id) })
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
