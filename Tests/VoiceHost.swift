import Darwin
import Foundation

#if MEMORY_MIC
  import CoreImage
#endif

// Synthetic audio only. This fixture never opens a physical mic, sends a
// hotkey, or interacts with the user's real pairings or dictation app.
private final class FakePush: DictationProvider {
  var running = true
  func prepareInput() -> FlowInput.State { .switching }
  func inputReady() -> Bool { true }
  func press() -> Bool {
    print("Pressed")
    fflush(stdout)
    return true
  }
  func release() {
    print("Released")
    fflush(stdout)
  }
}
#if MEMORY_MIC
  // Simulate the receiver disappearing without touching Core Audio.
  private final class MemoryMic: MicrophoneSink {
    let uid = "stub"
    let disconnected: URL
    init(_ folder: URL) { disconnected = folder.appendingPathComponent("disconnected") }
    var receiving: Bool { !FileManager.default.fileExists(atPath: disconnected.path) }
    func start() throws {}
    func write(_ data: Data) -> Bool { true }
    func stop() {}
    func invalidate() {}
  }
#endif

// Simulate a burst larger than the HAL's eight slots. The driver silently
// rejects excess writes, so check pacing as well as byte-for-byte delivery.
private func checkSkydivePlayout() throws {
  var writes = [(Double, Data)]()
  let writeLock = NSLock()
  let sink = SkydiveInput(SkydiveRoute(
    installed: { true }, current: { SkydiveRoute.uid }, select: { _ in preconditionFailure() },
    running: { true }, listeners: { .init(skydive: true, onPhone: true) },
    send: { block in
      if !block.isEmpty {
        writeLock.withLock { writes.append((ProcessInfo.processInfo.systemUptime, block)) }
      }
      return true
    }, remember: { _ in }))
  let batch = (1...24).map { Data(repeating: UInt8($0), count: VoicePCM.byteCount) }
  try sink.start()
  for block in batch { precondition(sink.write(block)) }
  Thread.sleep(forTimeInterval: sink.finishDelay())
  sink.stop()
  writeLock.withLock {
    precondition(writes.map { $0.1 } == batch)
    precondition(writes.last!.0 - writes.first!.0 >= 0.18)
    writes.removeAll()
  }
  try sink.start()
  for block in batch.prefix(6) { precondition(sink.write(block)) }
  sink.stop() // interrupted before prefill
  writeLock.withLock { precondition(writes.isEmpty) }
  try sink.start()
  for block in batch.suffix(4) { precondition(sink.write(block)) }
  Thread.sleep(forTimeInterval: sink.finishDelay())
  sink.stop()
  writeLock.withLock { precondition(writes.map { $0.1 } == Array(batch.suffix(4))) }
  let inDriver = DispatchSemaphore(value: 0)
  let releaseDriver = DispatchSemaphore(value: 0)
  var held = false
  let slow = SkydiveInput(SkydiveRoute(
    installed: { true }, current: { SkydiveRoute.uid }, select: { _ in preconditionFailure() },
    running: { true }, listeners: { .init(skydive: true, onPhone: true) },
    send: { block in
      if !held && !block.isEmpty {
        held = true
        inDriver.signal()
        _ = releaseDriver.wait(timeout: .now() + 1.5)
      }
      return true
    }, remember: { _ in }))
  try slow.start()
  for block in batch.prefix(14) { precondition(slow.write(block)) }
  precondition(inDriver.wait(timeout: .now() + 1) == .success)
  let entered = ProcessInfo.processInfo.systemUptime
  precondition(slow.write(batch[14]))
  slow.stop()
  let elapsed = ProcessInfo.processInfo.systemUptime - entered
  releaseDriver.signal()
  precondition(elapsed < 0.25, "The host waited on a blocked driver")
  print("PASS · paced Skydive burst, cancellation, final samples and stalled driver isolation")
}

@main struct VoiceTest {
  static func main() throws {
    if CommandLine.arguments[1] == "--playout" { return try checkSkydivePlayout() }
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    #if MEMORY_MIC
      let mic = MemoryMic(folder)
    #else
      let mic = try PhoneMicrophone()
    #endif
    let provider = FakePush()
    @Sendable func flag(_ name: String) -> Bool {
      FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }
    var sky: MicrophoneSink?
    #if MEMORY_MIC
      var selection = "Laptop"
      var nonzero = 0
      sky = SkydiveInput(SkydiveRoute(
        installed: { !flag("missingDriver") },
        current: { flag("userChanged") ? "Headset" : selection },
        select: { next in
          selection = next
          print("Input:", next)
          fflush(stdout)
        },
        running: { !flag("skyClosed") },
        listeners: {
          var readers = ["com.apple.replayd"]
          if flag("busyMic") { readers.append("test.other-app") }
          return SkydiveAudio.inputListeners(readers, voiceActive: { flag("menuBusy") ? nil : !flag("muted") },
            reading: { selection == SkydiveRoute.uid && !flag("disconnected") })
        },
        send: { block in
          if block.isEmpty { nonzero = 0 }
          else if block.contains(where: { $0 != 0 }) {
            nonzero += 1
            if nonzero == 3 { print("Received phone samples"); fflush(stdout) }
          }
          return true
        },
        remember: { _ in }))
    #endif
    let bridge = VoiceBridge(mic, provider: provider, skydive: sky)
    bridge.interruptionAlert = {
      print("Mac alert")
      fflush(stdout)
    }
    let support = folder.appendingPathComponent("Fixture")
    #if AIRCONTROL_AWAY_TEST
      let model = try AppModel(support: support, web: folder.appendingPathComponent("Site"))
      let session = model.session
      session.perform = { _ in nil }
      model.paused = false
      var startedLAN = false, droppedLAN = false, restoredLAN = false, paused = false
    #else
      let session = try Pairing(folder: support)
    #endif
    let identity = try VoiceIdentity(host: "aircontrol-test.local", folder: folder)
    try identity.certificate.write(to: folder.appendingPathComponent("fixture.cer"))
    let loop = LAN(
      ip: "127.0.0.1", mask: 0xff00_0000, interface: "lo0", host: "aircontrol-test.local")
    #if AIRCONTROL_AWAY_TEST
      let testPort: UInt16 = 18439
      let away = model.away
      away.origins = { ["https://127.0.0.1:18439"] }
      away.select(.system)
      model.network(current: nil)  // A private-only launch must be enough.
      session.openAway = {
        try! Data().write(to: folder.appendingPathComponent("open-request"))
      }
    #else
      let testPort: UInt16 = 18429
    #endif
    let server = try LocalServer(
      lan: loop, port: testPort, web: folder.appendingPathComponent("Site"), engine: session,
      identity: identity.identity)
    #if AIRCONTROL_AWAY_TEST
      server.roamingOrigins = {
        guard let address = away.address else { return [] }
        return [String(address.dropLast())]
      }
    #endif
    session.computerName = "Living Room Mac"
    let locked = { FileManager.default.fileExists(atPath: folder.appendingPathComponent("locked").path) }
    session.consoleLock = { locked() }
    session.state = {
      var result: Fields = [
        "name": session.displayName, "voiceEnabled": true,
        "flowRunning": true, "permission": true, "player": "Notes", "locked": locked(), "awake": 0,
        "volume": 50, "brightness": 60,
      ]
      #if AIRCONTROL_AWAY_TEST
        if !FileManager.default.fileExists(atPath: folder.appendingPathComponent("hide").path) {
          result["awayHost"] = away.host
          result["awayState"] = "ready"
          if !droppedLAN, FileManager.default.fileExists(atPath: folder.appendingPathComponent("advertise").path) {
            result["homeHost"] = "wifi-demo.lancert.dev"
          }
        } else {
          result["awayState"] = "off"
        }
      #elseif MEMORY_MIC
        if let network = try? String(contentsOf: folder.appendingPathComponent("network"), encoding: .utf8) {
          result["homeHost"] = network + ".lancert.dev"
          result["bonjourHost"] = "aircontrol-test.local"
          result["awayHost"] = "travel.tail123.ts.net"
          result["awayState"] = "ready"
        }
      #endif
      if flag("skydive") {
        if flag("missingDriver") { result["skydive"] = "install" }
        else if flag("restartDriver") { result["skydive"] = "restart" }
        else { result["skydive"] = flag("skyClosed") ? "open" : "ready" }
        provider.running = false
        result["flowRunning"] = false
      }
      return result
    }
    session.keyboardTarget = {
      if flag("skydive") { print("Field requested"); fflush(stdout); return ["editable": false] }
      return ["target": "test", "targetName": "Notes", "editable": true]
    }
    #if MEMORY_MIC
      let card = CIImage(color: CIColor(red: 0.18, green: 0.2, blue: 0.24)).cropped(
        to: CGRect(x: 0, y: 0, width: 960, height: 540))
      let context = CIContext()
      let colors = CGColorSpace(name: CGColorSpace.sRGB)!
      let jpeg = context.jpegRepresentation(of: card, colorSpace: colors)!
      let preview = context.jpegRepresentation(
        of: card.transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5)), colorSpace: colors)!
      session.screenFrame = { _, _, reduced, _ in reduced == .voice ? preview : jpeg }
    #endif
    session.voice = { msg, id, phone in
      if msg.op == "voiceStart" {
        if msg.voiceMode == "skydive" {
          return bridge.start(id: id, phone: phone, mode: msg.voiceMode) {
            !locked() && session.phones.contains(where: { $0.owns(phone) && $0.canUseSkydive })
          }
        }
        return bridge.start(id: id, phone: phone, mode: msg.voiceMode) { msg.target == "test" }
      }
      return bridge.handle(msg, id: id, phone: phone)
    }
    session.voiceEnded = { bridge.disconnect($0) }
    session.begin()
    server.start { problem in
      if let problem {
        print(problem)
        exit(1)
      }
      try! json([
        "uid": mic.uid,
        "key": session.advertisedKey, "ticket": session.invite?.ticket ?? "",
      ]).write(
        to: folder.appendingPathComponent("test.json"), options: .atomic)
    }
    let _ = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
      #if MEMORY_MIC
        #if AIRCONTROL_AWAY_TEST
          func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
          }
          if away.failed { print(away.message); exit(1) }
          if !startedLAN, away.address != nil {
            precondition(model.running && session.available && !model.lanRunning && model.usingAwayQR)
            startedLAN = true
            model.network(current: loop)
          }
          if let address = away.address, model.lanRunning, !exists("address") {
            try! Data(address.utf8).write(to: folder.appendingPathComponent("address"), options: .atomic)
          }
          if exists("no-lan"), !droppedLAN {
            let address = away.address
            droppedLAN = true
            server.stop()
            model.network(current: nil)
            precondition(model.running && session.available && !model.lanRunning && address == away.address)
          }
          if exists("restore-lan"), !restoredLAN {
            restoredLAN = true
            model.network(force: true, current: loop)
            precondition(model.running && session.available && away.address != nil)
          }
          if restoredLAN && model.lanRunning && !exists("restored") {
            try! Data().write(to: folder.appendingPathComponent("restored"))
          }
          if paused != exists("pause") {
            paused.toggle()
            model.paused = paused
            model.network(force: true, current: nil)
            if paused { precondition(!session.available && away.address == nil) }
          }
          if exists("done") {
            model.stop()
            away.select(.off)
          }
        #endif
        for action in ["enableSky", "disableSky"] {
          if flag(action), let phone = session.phones.first {
            try! session.allowSkydive(phone, action == "enableSky")
            try! FileManager.default.removeItem(at: folder.appendingPathComponent(action))
          }
        }
        for action in ["enableLogin", "disableLogin"] {
          let flag = folder.appendingPathComponent(action)
          if FileManager.default.fileExists(atPath: flag.path), let phone = session.phones.first {
            try! session.allowUnlock(phone, action == "enableLogin")
            try! FileManager.default.removeItem(at: flag)
          }
        }
        let review = folder.appendingPathComponent("review")
        if FileManager.default.fileExists(atPath: review.path) {
          try! session.setAutomaticNearby(false)
          try! FileManager.default.removeItem(at: review)
        }
        if let request = session.request,
          FileManager.default.fileExists(atPath: folder.appendingPathComponent("allow").path)
        {
          try! session.decide(request, allow: true)
          try! FileManager.default.removeItem(at: folder.appendingPathComponent("allow"))
        }
        if let phone = session.phones.first,
          FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("disablePointer").path)
        {
          try! session.edit(phone.id, alias: "Living Room Phone", pointer: false)
          try! FileManager.default.removeItem(at: folder.appendingPathComponent("disablePointer"))
        }
      #endif
      if FileManager.default.fileExists(atPath: folder.appendingPathComponent("done").path) {
        bridge.stop()
        server.stop()
        mic.invalidate()
        exit(0)
      }
    }
    withExtendedLifetime(server) { RunLoop.main.run() }
  }
}
