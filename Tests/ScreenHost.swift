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
    var cursorX = 140, cursorY = 120
    var volume = 35, brightness = 50
    var fitted = false
    let ipad = CGSize(width: 1050, height: 780)
    precondition(DisplayFit.score(width: 1280, height: 960, retina: true, ipad) <
      DisplayFit.score(width: 1920, height: 1200, retina: false, ipad))
    func cursor() -> Fields {
      let position = folder.appendingPathComponent("cursor-x")
      let x = (try? String(contentsOf: position, encoding: .utf8)).flatMap(Int.init) ?? cursorX
      return ["display": 1, "width": 960, "height": 540, "x": x, "y": cursorY, "fitActive": fitted]
    }
    engine.screenFrame = { id, _, _, showCursor in
      if flag("blocked") { return json(["error": "permission"]) }
      let count = (pulls[id] ?? 0) + 1
      pulls[id] = count
      if count == 1 {
        print("Start")
        fflush(stdout)
        return json(["waiting": true])
      }
      let jpeg = cards[flag("blue") ? 1 : 0]
      return showCursor ? ScreenView.frameEnvelope(cursor(), jpeg) : jpeg
    }
    engine.screenEnded = { id in
      if let count = pulls.removeValue(forKey: id) {
        if fitted { print("Restored on exit"); fitted = false }
        print("End", count)
        fflush(stdout)
      }
    }
    engine.screenFit = { id, _, size in
      precondition(pulls[id, default: 0] > 1)
      fitted = size != nil
      if let size { print("Fit request", Int(size.width), Int(size.height)) }
      else { print("Restore request") }
      fflush(stdout)
      return ["fitActive": fitted, "message": fitted ? "Mac display scaled to fit." : "Mac display restored."]
    }
    engine.state = {
      [
        "name": engine.displayName, "permission": true, "locked": flag("locked"), "awake": 0,
        "volume": volume, "brightness": brightness, "player": "Safari", "voiceEnabled": true, "flowRunning": true,
        "voiceHost": flag("automatic") ? "studio-fox.lancert.dev" : test.host,
      ]
    }
    engine.screenInputAllowed = { _ in !pulls.isEmpty && !flag("locked") }
    engine.screenCursor = { _ in cursor() }
    engine.keyboardTarget = {
      if flag("protected") { return ["keyTarget": "", "keyError": "This Mac prompt requires local keyboard input."] }
      if flag("readonly") { return ["keyTarget": "notes", "targetName": "Notes"] }
      return ["target": "edit", "keyTarget": "notes", "targetName": "Notes", "editable": true]
    }
    engine.insertText = { message, allowed, finish in
      precondition(allowed() && message.op == "screenText")
      precondition(message.text == "Screen test" && flag("readonly") && !flag("protected"))
      print("Text sent")
      fflush(stdout)
      finish(nil)
    }
    var dragging = false
    engine.releaseMouse = {
      precondition(dragging)
      dragging = false
      print("Input dragEnd")
      fflush(stdout)
    }
    engine.perform = { m in
      if m.op == "volume", let value = m.value { volume = value }
      if m.op == "brightness", let value = m.value { brightness = value }
      if m.op == "swipe" {
        precondition(["left", "right", "up", "down"].contains(m.special ?? ""))
        print("Swipe", m.special!)
        fflush(stdout)
        return nil
      }
      if m.op == "screenKey" {
        if flag("protected") { return "This Mac prompt requires local keyboard input." }
        precondition(m.target == nil && m.keystrokes == nil)
        print("Key", m.special ?? String(m.keyCode ?? -1))
        fflush(stdout)
        return nil
      }
      if m.op == "dragStart" {
        precondition(!dragging)
        dragging = true
      }
      if m.op == "dragMove" { precondition(dragging) }
      if m.op == "move" || m.op == "dragMove" {
        cursorX = max(0, min(959, cursorX + (m.x ?? 0)))
        cursorY = max(0, min(539, cursorY + (m.y ?? 0)))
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
