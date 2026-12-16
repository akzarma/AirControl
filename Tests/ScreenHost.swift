import CoreImage
import Darwin
import Foundation

// Synthetic test card through the production encoder and socket, with no
// display, Accessibility or microphone access. Loopback is test-build only.
@main struct ScreenHost {
  static func main() throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    let test = LAN(
      ip: "127.0.0.1", mask: 0xff00_0000, interface: "lo0", host: "aircontrol-test.local")
    let engine = try Pairing(folder: folder)
    engine.computerName = "Studio Mac"
    let server = try LocalServer(
      lan: test, port: 18428, web: folder.appendingPathComponent("Site"), engine: engine)
    let rect = CGRect(x: 0, y: 0, width: 960, height: 540)
    let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!.cropped(to: rect)
    let encoder = ScreenEncoder()
    let cards = [CIColor.red, CIColor.blue].map { color -> Data in
      let image = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 410, height: 540))
      return encoder.jpeg(image.composited(over: noise))!
    }
    precondition(cards.allSatisfy { $0.count > 65535 })
    nonisolated func flag(_ key: String) -> Bool {
      FileManager.default.fileExists(atPath: folder.appendingPathComponent(key).path)
    }
    var pulls: [UUID: Int] = [:]
    engine.screenFrame = { id, _, _ in
      if flag("blocked") { return json(["error": "permission"]) }
      let count = (pulls[id] ?? 0) + 1
      pulls[id] = count
      if count == 1 {
        print("Start")
        fflush(stdout)
        return json(["waiting": true])
      }
      return cards[flag("blue") ? 1 : 0]
    }
    engine.screenEnded = { id in
      if let count = pulls.removeValue(forKey: id) {
        print("End", count)
        fflush(stdout)
      }
    }
    engine.state = {
      [
        "name": engine.displayName, "permission": true, "locked": flag("locked"), "awake": 0,
        "volume": 35, "player": "Safari", "voiceEnabled": true, "flowRunning": true,
        "voiceHost": flag("automatic") ? "studio-fox.lancert.dev" : test.host,
      ]
    }
    engine.keyboardTarget = {
      if flag("protected") { return ["keyTarget": "", "keyError": "This Mac prompt requires local keyboard input."] }
      if flag("readonly") { return ["keyTarget": "notes", "targetName": "Notes"] }
      return ["target": "edit", "keyTarget": "notes", "targetName": "Notes", "editable": true]
    }
    engine.insertText = { message, allowed, finish in
      precondition(allowed() && message.keystrokes == true && message.target == "notes")
      precondition(message.text == "Screen test" && flag("readonly") && !flag("protected"))
      print("Text sent")
      fflush(stdout)
      finish(nil)
    }
    engine.perform = { m in
      if m.op == "type" {
        precondition(m.target == "notes" && m.keystrokes == true && !flag("protected"))
        print("Key", m.special ?? "unknown")
        fflush(stdout)
        return nil
      }
      print("Input", m.op, m.x ?? 0, m.y ?? 0)
      fflush(stdout)
      return nil
    }
    let _ = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
      guard let first = engine.phones.first else { return }
      guard flag("revoke") || flag("grant") else { return }
      let enabled = flag("grant") && !flag("revoke")
      if first.canViewScreen != enabled {
        try! engine.allowScreen(first.id, enabled: enabled)
        let saved = try! Pairing(folder: folder)
        precondition(saved.phones == engine.phones)
      }
    }
    server.start { issue in
      guard issue == nil else { exit(1) }
      print("Ready", cards[0].count)
      fflush(stdout)
    }
    withExtendedLifetime(server) { RunLoop.main.run() }
  }
}
