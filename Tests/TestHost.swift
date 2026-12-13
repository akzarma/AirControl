import Darwin
import Foundation

// Local integration harness only. No event injection, power or volume APIs.
@main struct Harness {
  static func main() throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    let web = URL(fileURLWithPath: CommandLine.arguments[2])
    let engine = try Pairing(folder: folder)
    // Exercise opt-in approval here. Connections.py also tests the automatic default.
    try engine.setAutomaticNearby(false)
    let test = LAN(ip: "127.0.0.1", mask: 0xff00_0000, interface: "lo0", host: "localhost")
    let server = try LocalServer(lan: test, port: 18427, web: web, engine: engine)
    engine.computerName = "Living Room Mac"
    engine.nearby = [["host": "studio.local", "name": "Studio Mac · Air Control 7BA532"]]
    precondition(LocalServer.validHost("studio.local") && !LocalServer.validHost("other.example"))
    var level = 46
    var brightness = 61
    var silent = false
    var minutes = 0
    let dir = folder.appendingPathComponent("params.json")
    engine.state = {
      let stale = folder.appendingPathComponent("stale")
      if FileManager.default.fileExists(atPath: stale.path) {
        try! FileManager.default.removeItem(at: stale)
        return ["error": "unpaired"]
      }
      var f: Fields = [
        "name": engine.displayName, "volume": level, "muted": silent,
        "brightness": brightness, "displayName": "Built-in display",
        "accessPane": "Device Control and Data Access",
        "permission": !FileManager.default.fileExists(
          atPath: folder.appendingPathComponent("denied").path),
        "player": "Safari", "awake": minutes * 60, "locked": false,
      ]
      if FileManager.default.fileExists(atPath: folder.appendingPathComponent("fixed").path) {
        f["brightness"] = nil
        f["displayName"] = nil
        f["volume"] = nil
        f["muted"] = nil
      }
      func has(_ flag: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(flag).path)
      }
      if has("playing") {
        f["playback"] = ["id": "track-1", "duration": 5437, "position": 2174, "rate": 1] as Fields
        f["media"] = ["status": "playing", "previous": true, "next": true] as Fields
      } else if has("paused") {
        f["media"] = ["status": "paused"]
      } else if has("stream") {
        f["media"] = ["status": "playing", "next": has("nextTrack")] as Fields
      }
      if has("desktop") { f["player"] = "" }
      return f
    }
    engine.keyboardTarget = {
      if FileManager.default.fileExists(atPath: folder.appendingPathComponent("inactive").path) {
        return ["error": "Click a regular text field.", "targetName": "Pages"]
      }
      return ["target": "test-app", "targetName": "Safari", "editable": true]
    }
    engine.perform = { req in
      switch req.op {
      case "type":
        guard req.target == "test-app" else { return "Wrong target" }
        if let special = req.special {
          precondition(req.text == nil)
          print("Special", special)
        } else {
          precondition(
            req.text == "Movie night 🎬\nनमस्ते" || req.text == String(repeating: "🪴", count: 900))
          print("Text delivered")
        }
      case "seek":
        precondition(req.target == "track-1" && (0...5437).contains(req.value ?? -1))
      case "mute": silent.toggle()
      case "volume": level = req.value ?? level
      case "brightness": brightness = req.value ?? brightness
      case "awake": minutes = req.value ?? 0
      default: break
      }
      if req.op == "scroll" { print("ScrollDelta", req.y ?? 0) }
      print("Simulated", req.op)
      fflush(stdout)
      return nil
    }
    let newCode: () -> Void = {
      engine.begin()
      try! json([
        "fragment": "#v1." + engine.advertisedKey + "." + engine.invite!.ticket
      ]).write(to: dir, options: .atomic)
    }
    let _ = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
      if !FileManager.default.fileExists(atPath: dir.path) { newCode() }
      if let item = engine.request {
        for decision in ["allow", "decline"] {
          let file = folder.appendingPathComponent(decision)
          if FileManager.default.fileExists(atPath: file.path) {
            try! FileManager.default.removeItem(at: file)
            try! engine.decide(item, allow: decision == "allow")
          }
        }
      }
      let flag = folder.appendingPathComponent("mouse-off")
      if let phone = engine.phones.first {
        let enabled = !FileManager.default.fileExists(atPath: flag.path)
        if phone.pointer != enabled {
          try! engine.edit(phone.id, alias: "Test Phone", pointer: enabled)
          let reopened = try! Pairing(folder: folder)
          precondition(reopened.phones == engine.phones && reopened.publicKey == engine.publicKey)
          print("Saved mouse", enabled)
          fflush(stdout)
        }
      }
    }
    server.start { problem in
      if let problem {
        print(problem)
        exit(1)
      }
      newCode()
      print("Ready")
      fflush(stdout)
    }
    withExtendedLifetime(server) { RunLoop.main.run() }
  }
}
