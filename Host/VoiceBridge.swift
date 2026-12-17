import AVFAudio
import Cocoa
import CoreAudio
import os

// The output is a standard Core Audio input. Only this thin adapter knows
// about the dictation application or its push-to-talk shortcut.
protocol DictationProvider: AnyObject {
  var running: Bool { get }
  func prepareInput() -> FlowInput.State
  func inputReady() -> Bool
  func press() -> Bool
  func release()
}

final class WisprFlow: DictationProvider {
  private static let bundle = "com.electron.wispr-flow"
  private var releaseEvent: CGEvent?
  private var route = FlowInput()
  private var restoreID = UUID()
  func prepareInput() -> FlowInput.State {
    restoreID = UUID()
    if route.prior != nil, route.ready() { return .ready }
    return route.begin()
  }
  func inputReady() -> Bool { route.ready() }
  private func restore(_ id: UUID, _ attempt: Int = 0) {
    guard restoreID == id, !route.restore(), attempt < 6 else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
      self?.restore(id, attempt + 1)
    }
  }
  static var installed: Bool {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil
  }
  var running: Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundle).isEmpty
  }
  func press() -> Bool {
    guard running, releaseEvent == nil,
      !CGEventSource.flagsState(.combinedSessionState).contains(.maskSecondaryFn),
      let down = CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: 63, keyDown: false)
    else { return false }
    down.type = .flagsChanged
    down.flags = .maskSecondaryFn
    up.type = .flagsChanged
    up.flags = []
    releaseEvent = up
    down.post(tap: .cghidEventTap)
    return true
  }
  func release() {
    releaseEvent?.post(tap: .cghidEventTap)
    releaseEvent = nil
    restoreID = UUID()
    restore(restoreID)
  }
  deinit {
    releaseEvent?.post(tap: .cghidEventTap)
    _ = route.restore()
  }

  // Flow's documented global Paste Last Transcript shortcut. The transcript
  // remains in Flow, and the phone never receives it or the Mac pasteboard.
  static func pasteLast() -> String? {
    guard !NSRunningApplication.runningApplications(withBundleIdentifier: bundle).isEmpty else {
      return "Open Wispr Flow on your Mac first."
    }
    let mods: CGEventFlags = [
      .maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn,
    ]
    guard CGEventSource.flagsState(.combinedSessionState).intersection(mods).isEmpty else {
      return "Release the Mac modifier keys and try again."
    }
    let sequence: [(CGKeyCode, Bool, CGEventFlags)] = [
      (59, true, .maskControl), (55, true, [.maskControl, .maskCommand]),
      (9, true, [.maskControl, .maskCommand]), (9, false, [.maskControl, .maskCommand]),
      (55, false, .maskControl), (59, false, []),
    ]
    var events = [CGEvent]()
    for (code, down, flags) in sequence {
      guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
        return "Shortcut unavailable."
      }
      if code != 9 { event.type = .flagsChanged }
      event.flags = flags
      events.append(event)
    }
    for event in events { event.post(tap: .cghidEventTap) }
    return nil
  }
}

// Mono signed 16-bit little endian. Keep in sync with mic-worklet.js.
enum VoicePCM {
  static let sampleRate = 24000
  static let frames = sampleRate / 100
  static let byteCount = frames * MemoryLayout<Int16>.size
  static let skydivePacketBlocks = 4
  static let duration = Double(frames) / Double(sampleRate)
}

enum VoiceReaderState { case ready, waiting, stopped }

protocol MicrophoneSink: AnyObject {
  var receiving: Bool { get }
  var readerState: VoiceReaderState { get }
  func takeAudioGap() -> Bool
  func discardPendingAudio()
  func start() throws
  func write(_ data: Data) -> Bool
  func finishDelay() -> Double
  func stop()
}

extension MicrophoneSink {
  var readerState: VoiceReaderState { receiving ? .ready : .stopped }
  func takeAudioGap() -> Bool { false }
  func discardPendingAudio() {}
  func finishDelay() -> Double { 0.09 }
}

// The Swift process.devices list can be empty for a live virtual input.
// Core Audio also exposes a separate, device-scoped reader signal.
func hasInputReader(_ device: AudioObjectID) -> Bool {
  var address = AudioObjectPropertyAddress(
    mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
    mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
  var size: UInt32 = 4, active: UInt32 = 0
  return device != 0
    && AudioObjectGetPropertyData(device, &address, 0, nil, &size, &active) == noErr
    && active != 0
}

@available(macOS 15.0, *)
final class PhoneMicrophone: MicrophoneSink {
  #if AIRCONTROL_TEST
    static let name = "AirControl Test Mic (Virtual)"
  #else
    static let name = "AirControl Mic (Virtual)"
  #endif
  private let player = AVAudioPlayerNode()
  private let engine = AVAudioEngine()
  private let format = AVAudioFormat(
    standardFormatWithSampleRate: Double(VoicePCM.sampleRate), channels: 1)!
  private var device: AudioObjectID = 0
  private var tap: AudioObjectID = 0
  private var queued = 0
  private var generation = 0
  private var observer: NSObjectProtocol?
  var onFailure: (() -> Void)?
  #if AIRCONTROL_TEST
    let uid = "app.aircontrol.test." + UUID().uuidString
  #else
    var uid: String { "app.aircontrol.local.mic.\(getuid())" }
  #endif
  enum Failure: LocalizedError {
    case unavailable
    var errorDescription: String? {
      "Couldn’t create AirControl Mic. Check the Mac audio output and reopen Voice Setup."
    }
  }

  init() throws {
    engine.attach(player)
    engine.connect(player, to: engine.mainMixerNode, format: format)
    engine.prepare()
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    var id: AudioObjectID = 0
    var size: UInt32 = 4
    var pid = getpid()
    guard
      AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject), &address, 4, &pid, &size, &id) == noErr, id != 0
    else { throw Failure.unavailable }

    // Never use a global tap or capture another process. Mute even when
    // nobody is listening so phone audio cannot feed back into the room.
    let description = CATapDescription(monoMixdownOfProcesses: [id])
    description.name = Self.name
    description.isPrivate = false
    description.muteBehavior = .muted
    guard AudioHardwareCreateProcessTap(description, &tap) == noErr else {
      throw Failure.unavailable
    }
    let settings: [String: Any] = [
      kAudioAggregateDeviceNameKey: Self.name, kAudioAggregateDeviceUIDKey: uid,
      kAudioAggregateDeviceIsPrivateKey: false, kAudioAggregateDeviceTapAutoStartKey: true,
      kAudioAggregateDeviceTapListKey: [
        [kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]
      ],
    ]
    func createDevice() -> Bool {
      var created: AudioObjectID = 0
      guard AudioHardwareCreateAggregateDevice(settings as CFDictionary, &created) == noErr
      else { return false }
      device = created
      return true
    }
    guard createDevice() || (Self.removeStaleDevice(uid: uid) && createDevice()) else {
      invalidate()
      throw Failure.unavailable
    }
    observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
    ) { [weak self] _ in self?.onFailure?() }
  }
  static func removeStaleDevice(uid: String) -> Bool {
    // Core Audio can retain an aggregate after a process exits unexpectedly.
    // Check its complete identity and leave any input currently in use alone.
    if let bundle = Bundle.main.bundleIdentifier,
      NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        .contains(where: { $0.processIdentifier != getpid() && !$0.isTerminated }) {
      return false
    }
    guard let stale = try? AudioHardwareSystem.shared.device(forUID: uid) else { return false }
    var composition = AudioObjectPropertyAddress(
      mSelector: kAudioAggregateDevicePropertyComposition, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: 0)
    var value: Unmanaged<CFDictionary>?
    var size = UInt32(MemoryLayout.size(ofValue: value))
    guard AudioObjectGetPropertyData(stale.id, &composition, 0, nil, &size, &value) == noErr,
      let fields = value?.takeRetainedValue() as? [String: Any],
      fields[kAudioAggregateDeviceNameKey] as? String == name,
      fields[kAudioAggregateDeviceUIDKey] as? String == uid,
      (fields[kAudioAggregateDeviceTapListKey] as? [Any])?.count == 1
    else { return false }
    var activity = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: 0)
    var running: UInt32 = 0
    size = UInt32(MemoryLayout.size(ofValue: running))
    guard AudioObjectGetPropertyData(stale.id, &activity, 0, nil, &size, &running) == noErr,
      running == 0 else { return false }
    return AudioHardwareDestroyAggregateDevice(stale.id) == noErr
  }
  var receiving: Bool { hasInputReader(device) }
  func start() throws {
    guard device != 0, tap != 0 else { throw Failure.unavailable }
    engine.prepare()
    try engine.start()
    player.play()
  }
  // One 10 ms PCM block. Cap queued audio instead of building up latency.
  func write(_ data: Data) -> Bool {
    guard engine.isRunning, player.isPlaying, data.count == VoicePCM.byteCount else { return false }
    if queued >= 3 { return true }
    guard
      let buffer = AVAudioPCMBuffer(
        pcmFormat: format, frameCapacity: AVAudioFrameCount(VoicePCM.frames)),
      let samples = buffer.floatChannelData?[0]
    else { return false }
    buffer.frameLength = AVAudioFrameCount(VoicePCM.frames)
    data.withUnsafeBytes { bytes in
      for i in 0..<VoicePCM.frames {
        samples[i] =
          Float(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)))
          / 32768
      }
    }
    let run = generation
    queued += 1
    player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self] _ in
      DispatchQueue.main.async { [weak self] in
        if let self, self.generation == run { self.queued = max(0, self.queued - 1) }
      }
    }
    return true
  }
  func stop() {
    generation += 1
    queued = 0
    player.stop()
    engine.stop()
  }
  func invalidate() {
    if let observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
    stop()
    if device != 0 {
      AudioHardwareDestroyAggregateDevice(device)
      device = 0
    }
    if tap != 0 {
      AudioHardwareDestroyProcessTap(tap)
      tap = 0
    }
  }
  deinit { invalidate() }
}

@available(macOS 15.0, *)
final class RecoverableFlowMic: MicrophoneSink {
  private var mic: PhoneMicrophone?
  var onFailure: (() -> Void)?
  var receiving: Bool { mic?.receiving == true }

  @discardableResult
  func prepare() throws -> PhoneMicrophone {
    if let mic { return mic }
    let device = try PhoneMicrophone()
    device.onFailure = { [weak self] in self?.onFailure?() }
    mic = device
    return device
  }

  func start() throws {
    if let existing = mic {
      do { try existing.start(); return }
      catch {
        existing.invalidate()
        mic = nil
      }
    }
    try prepare().start()
  }

  func write(_ data: Data) -> Bool { mic?.write(data) == true }
  func stop() { mic?.stop() }
}

// Both modes share a single owner and the approved phone's TLS socket.
// Only Flow requires a focused field, a shortcut and a dictation deadline.
final class VoiceBridge {
  private let flowOutput: MicrophoneSink
  private let skydiveOutput: MicrophoneSink?
  private var output: MicrophoneSink
  private(set) var usingSkydive = false
  private let provider: DictationProvider
  private var owner: UUID?
  private var peer: String?
  private var focusOK: (() -> Bool)?
  private var started = 0.0, last = 0.0, nextCheck = 0.0
  private var live = false, finishing = false, switching = false
  private var readerWait: Double?
  private var timer: Timer?
  var change: ((Bool) -> Void)?
  var interruptionAlert: (() -> Void)?
  private let log = Logger(subsystem: "app.aircontrol.local.mac", category: "Connection")
  var active: Bool { owner != nil }
  var running: Bool { provider.running }
  var now: Double { ProcessInfo.processInfo.systemUptime }
  init(_ output: MicrophoneSink, provider: DictationProvider, skydive: MicrophoneSink? = nil) {
    self.flowOutput = output
    self.skydiveOutput = skydive
    self.output = output
    self.provider = provider
  }
  func start(id: UUID, phone: String, manual: Bool = false, mode: String? = nil, validate: @escaping () -> Bool)
    -> Fields
  {
    guard !active else { return ["error": "Voice is already in use.", "voiceBusy": true] }
    if mode == "skydive" {
      guard !manual, let sink = skydiveOutput, validate() else {
        return ["error": "Allow Skydive mic for this phone in AirControl → Saved Devices."]
      }
      do { try sink.start() } catch {
        sink.stop()
        return ["error": error.localizedDescription]
      }
      output = sink
      usingSkydive = true
      switching = false
      return begin(id: id, phone: phone, validate: validate)
    }
    guard mode == nil || mode == "wispr" else { return ["error": "Unknown microphone mode."] }
    output = flowOutput
    guard provider.running else { return ["error": "Open Wispr Flow on your Mac first."] }
    guard validate() else { return ["error": "Select a text field on your Mac and try again."] }
    do { try output.start() } catch {
      output.stop()
      return ["error": "Check AirControl Mic on your Mac."]
    }
    let route = manual ? FlowInput.State.ready : provider.prepareInput()
    switching = route == .switching
    guard route != .unavailable else {
      output.stop()
      provider.release()
      return [
        "error": "Couldn’t read Flow’s microphone menu. Open Wispr Flow on the Mac and try again.",
        "manualInput": true,
      ]
    }
    guard switching || (validate() && provider.press()) else {
      provider.release()
      output.stop()
      return ["error": "Open Wispr Flow and check its Fn shortcut."]
    }
    return begin(id: id, phone: phone, validate: validate)
  }
  private func checkSkydiveReader() -> Bool {
    switch output.readerState {
    case .ready:
      readerWait = nil
      return true
    case .stopped:
      return false
    case .waiting:
      if readerWait == nil {
        readerWait = now
        output.discardPendingAudio()
      }
      return now - (readerWait ?? now) < 1.25
    }
  }

  private func begin(id: UUID, phone: String, validate: @escaping () -> Bool) -> Fields {
    owner = id
    peer = phone
    focusOK = validate
    last = now
    started = last
    nextCheck = last + (switching ? 0.05 : 0)
    live = false
    finishing = false
    timer = Timer.scheduledTimer(withTimeInterval: 0.20, repeats: true) { [weak self] _ in
      guard let self else { return }
      let stalled = self.now - self.last > 1.25
      // Buffered Skydive audio may still be draining between packets.
      let lostReader = self.usingSkydive && self.live && (self.finishing || self.now >= self.nextCheck)
        && (self.finishing ? !self.output.receiving : !self.checkSkydiveReader())
      if stalled || lostReader || self.focusOK?() != true
        || (!self.usingSkydive && (self.now - self.started > 120 || !self.provider.running))
      {
        // A frozen phone may never get a chance to play its warning.
        let warn = stalled && self.live && !self.finishing
        if self.usingSkydive {
          let reason = stalled ? "audio packets stopped arriving" : lostReader ? "Mac lost the mic reader"
            : "authorization changed"
          self.log.notice("Skydive ended: \(reason, privacy: .public)")
        }
        self.stop()
        if warn { self.interruptionAlert?() }
      }
    }
    change?(true)
    var result: Fields = ["ok": true, "voiceMode": usingSkydive ? "skydive" : "wispr"]
    if usingSkydive { result["audioBlocks"] = VoicePCM.skydivePacketBlocks }
    return result
  }
  func handle(_ msg: Message, id: UUID, phone: String) -> Fields {
    guard id == owner, phone == peer, !finishing else {
      return ["error": "Voice stopped. Check your Mac."]
    }
    if msg.op == "voiceEnd" {
      if live && msg.confirmation == "interrupted" {
        // Only the owner of an active stream can request the fallback.
        stop()
        interruptionAlert?()
        return ["ok": true]
      }
      if usingSkydive && live && (focusOK?() != true || !output.receiving) {
        stop()
        return ["error": "Skydive stopped listening or the Mac input changed."]
      }
      finishing = true
      // Keep the owning socket alive until the last audio reaches the mic.
      // Disconnect, permission loss and interruption still cancel immediately.
      let delay = output.finishDelay()
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.disconnect(id) }
      return ["ok": true, "drainMs": Int(ceil(delay * 1000))]
    }
    let maxBlocks = usingSkydive ? VoicePCM.skydivePacketBlocks : 1
    let blockSize = VoicePCM.byteCount
    guard msg.op == "voiceAudio", let encoded = msg.audio,
      encoded.utf8.count <= 4 * ((maxBlocks * blockSize + 2) / 3),
      let bytes = Data(base64Encoded: encoded), !bytes.isEmpty, bytes.count.isMultiple(of: blockSize),
      bytes.count <= maxBlocks * blockSize
    else {
      stop()
      return ["error": "Voice stream interrupted."]
    }
    let late = abs(now - msg.t) > 0.45
    if !late { last = now }
    if switching {
      if last - started > 1.5 {
        stop()
        return [
          "error": "Flow didn’t confirm AirControl Mic. Check the microphone menu.",
          "manualInput": true,
        ]
      }
      if last >= nextCheck {
        nextCheck = last + 0.06
        if provider.inputReady() {
          guard focusOK?() == true, provider.press() else {
            stop()
            return ["error": "Check the text field and Fn shortcut."]
          }
          switching = false
          started = last
        }
      }
      return ["ok": true, "listening": false]
    }
    if last >= nextCheck {
      nextCheck = last + (usingSkydive ? 0.12 : 0.08)
      let listening = usingSkydive && live ? checkSkydiveReader() : output.receiving
      if !listening && (live || last - started > (usingSkydive ? 3.5 : 2)) {
        if usingSkydive {
          log.notice("Skydive Mac input reader not ready")
          let issue = live ? "Skydive stopped listening or the Mac input changed." :
            "Skydive hasn’t picked up the phone. Check Voice on your Mac."
          stop()
          return ["error": issue]
        }
        stop()
        return [
          "error": "In Wispr Flow, choose AirControl Mic (Virtual) and set Push to talk to Fn.",
          "checkInput": true,
        ]
      }
      live = listening
    }
    if live && !late && readerWait == nil {
      for offset in stride(from: 0, to: bytes.count, by: blockSize) {
        let block = bytes.count == blockSize ? bytes : bytes.subdata(in: offset..<(offset + blockSize))
        guard output.write(block) else {
          let retry = usingSkydive
          if retry { log.notice("Skydive audio playout queue could not accept a packet") }
          let issue = retry ? "Skydive audio stalled. Tap to retry." : "Audio output changed. Tap to try again."
          stop()
          return ["error": issue, "voiceRetry": retry]
        }
      }
    }
    var reply: Fields = ["ok": true, "listening": live]
    if usingSkydive && live && (output.takeAudioGap() || late || readerWait != nil) {
      reply["audioGap"] = true
    }
    return reply
  }
  func disconnect(_ id: UUID) { if owner == id { stop() } }
  func stop() {
    timer?.invalidate()
    timer = nil
    guard active else { return }
    if !usingSkydive { provider.release() }
    output.stop()
    output = flowOutput
    usingSkydive = false
    focusOK = nil
    readerWait = nil
    owner = nil
    peer = nil
    live = false
    finishing = false
    switching = false
    change?(false)
  }
  deinit { stop() }
}
