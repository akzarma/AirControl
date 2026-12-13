import Darwin
import Foundation

#if MEMORY_MIC
  import CoreImage
#endif

// Synthetic audio only. This fixture never opens a physical mic, sends a
// hotkey, or interacts with the user's real pairings or dictation app.
private final class FakePush: DictationProvider {
  let running = true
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

@main struct VoiceTest {
  static func main() throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    #if MEMORY_MIC
      let mic = MemoryMic(folder)
    #else
      let mic = try PhoneMicrophone()
    #endif
    let provider = FakePush()
    let bridge = VoiceBridge(mic, provider: provider)
    bridge.interruptionAlert = {
      print("Mac alert")
      fflush(stdout)
    }
    let session = try Pairing(folder: folder.appendingPathComponent("Fixture"))
    let identity = try VoiceIdentity(host: "aircontrol-test.local", folder: folder)
    try identity.certificate.write(to: folder.appendingPathComponent("fixture.cer"))
    let loop = LAN(
      ip: "127.0.0.1", mask: 0xff00_0000, interface: "lo0", host: "aircontrol-test.local")
    let server = try LocalServer(
      lan: loop, port: 18429, web: folder.appendingPathComponent("Site"), engine: session,
      identity: identity.identity)
    session.computerName = "Living Room Mac"
    session.state = {
      [
        "name": session.displayName, "voiceEnabled": true,
        "flowRunning": true, "permission": true, "player": "Notes", "locked": false, "awake": 0,
        "volume": 50, "brightness": 60,
      ]
    }
    session.keyboardTarget = { ["target": "test", "targetName": "Notes", "editable": true] }
    #if MEMORY_MIC
      let card = CIImage(color: CIColor(red: 0.18, green: 0.2, blue: 0.24)).cropped(
        to: CGRect(x: 0, y: 0, width: 960, height: 540))
      let jpeg = CIContext().jpegRepresentation(
        of: card, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!
      session.screenFrame = { _, _ in jpeg }
    #endif
    session.voice = { msg, id, phone in
      if msg.op == "voiceStart" {
        return bridge.start(id: id, phone: phone) { msg.target == "test" }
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
        "key": session.advertisedKey, "ticket": session.invite!.ticket,
      ]).write(
        to: folder.appendingPathComponent("test.json"), options: .atomic)
    }
    let _ = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
      #if MEMORY_MIC
        if let phone = session.phones.first, phone.screenView != true,
          FileManager.default.fileExists(atPath: folder.appendingPathComponent("screen").path)
        {
          try! session.allowScreen(phone.id, enabled: true)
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
