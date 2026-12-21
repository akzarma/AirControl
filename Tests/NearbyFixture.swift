#if AIRCONTROL_TEST
import Foundation

// Disposable, loopback-only Mac. Has no access to Controls, ScreenCaptureKit
// or existing AirControl pairings.
@main struct Fixture {
  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let session = try Pairing(folder: root)
    session.computerName = "Test Mac"
    let host = NearbyHost(session)
    host.changed = { ready in
      if ready, let port = host.testPort {
        let info = json(["port": Int(port), "id": session.advertisedKey])
        try! info.write(to: root.appendingPathComponent("endpoint"), options: .atomic)
      }
    }
    session.state = {
      ["name": session.displayName, "volume": 49, "brightness": 32, "awake": 0,
       "permission": true, "locked": false, "player": "Test", "voiceEnabled": false]
    }
    @Sendable func mark(_ name: String) {
      let url = root.appendingPathComponent(name)
      if !FileManager.default.fileExists(atPath: url.path) { try! Data().write(to: url) }
    }
    @Sendable func consume(_ name: String) -> Bool {
      (try? FileManager.default.removeItem(at: root.appendingPathComponent(name))) != nil
    }
    session.perform = { message in
      if message.op == "click" { mark("clicked") }
      return nil
    }
    session.screenFrame = { _, _, _, _ in mark("screen"); return Data([255, 216, 255, 217]) }
    session.change = { if let pending = session.request, pending.direct { mark("pending") } }
    host.start()
    let _ = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
      if consume("stop") { host.stop(); exit(0) }
      if consume("interrupt") { host.interruptTests(); session.resetConnection() }
      if consume("approve"), let request = session.request {
        precondition(request.direct && session.automaticNearby && request.address.hasPrefix("Nearby · "))
        try! session.decide(request, allow: true)
      }
      if consume("drop") { host.stop(); session.resetConnection(); host.start() }
      if consume("revoke"), let phone = session.phones.first { try! session.revoke(phone.id) }
      if !session.lastSeen.isEmpty { mark("connected") }
    }
    RunLoop.main.run()
  }
}
#endif
