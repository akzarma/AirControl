import Foundation

// Pure value tests. No calls to a user's player, screen, keyboard or clipboard.
@main struct NativeChecks {
  static func main() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let firstMac = try! Pairing(folder: root)
    let secondMac = try! Pairing(folder: root.appendingPathComponent("Second"))
    firstMac.computerName = "Living Room MacBook"
    secondMac.computerName = firstMac.computerName
    precondition(firstMac.serviceName.hasPrefix("Living Room MacBook · Air Control "))
    precondition(firstMac.serviceName != secondMac.serviceName)
    precondition(firstMac.serviceSuffix == (try! Pairing(folder: root)).serviceSuffix)
    firstMac.computerName = String(repeating: "Mac 👨‍👩‍👦", count: 10)
    precondition(
      firstMac.serviceName.utf8.count <= 63
        && firstMac.serviceName.hasSuffix(firstMac.serviceSuffix))
    print("PASS · Stable, distinct Bonjour labels preserve their suffix for long Unicode names")
    var selected = "Built-in mic"
    var choices = [
      "Auto-detect (Default)", "Built-in mic", "AirControl Mic (Virtual) (Aggregate)", "USB",
    ]
    var attempts = [String]()
    var routing = FlowInput {
      choices.map { name in
        FlowInput.Choice(
          name: name, checked: selected == name, enabled: true,
          choose: {
            attempts.append(name)
            selected = name
            return true
          })
      }
    }
    precondition(routing.begin() == .switching && routing.ready())
    precondition(routing.restore() && selected == "Built-in mic")
    selected = choices[0]
    precondition(routing.begin() == .switching && routing.ready())
    choices[0] = "Auto-detect (New device)"
    precondition(routing.restore() && selected == choices[0])
    precondition(routing.begin() == .switching && routing.ready())
    selected = "USB"
    precondition(routing.restore() && selected == "USB")
    selected = choices[2]
    let previousCount = attempts.count
    precondition(routing.begin() == .ready && routing.restore() && attempts.count == previousCount)
    choices.remove(at: 2)
    precondition(routing.begin() == .unavailable && attempts.count == previousCount)
    var delayedDevice = "Local"
    var nextChoice = ""
    var slow = FlowInput {
      ["Local", "AirControl Mic (Virtual)"].map { name in
        FlowInput.Choice(
          name: name, checked: name == delayedDevice, enabled: true,
          choose: {
            nextChoice = name
            return true
          })
      }
    }
    precondition(slow.begin() == .switching && !slow.ready())
    delayedDevice = nextChoice
    precondition(slow.ready() && !slow.restore() && nextChoice == "Local")
    delayedDevice = nextChoice
    precondition(slow.restore() && slow.prior == nil)
    print("PASS · Temporary Flow input, restore, manual override and missing device")
    let invalid = [
      "Volume", "Zoom", "Live seek", "Brightness", "Download progress", "Playback speed",
    ]
    for label in invalid {
      precondition(
        MediaPosition.read(label: label, description: "", value: 50, maximum: 300) == nil)
    }
    precondition(MediaPosition.read(label: "Seek", description: "", value: 0.4, maximum: 1) == nil)
    precondition(
      MediaPosition.read(label: "Seek", description: "", value: 20, maximum: .infinity) == nil)
    precondition(
      MediaPosition.read(label: "Seek", description: "", value: 100, maximum: 100) == nil)
    let unit = MediaPosition.read(
      label: "Scrubber", description: "1:05 / 2:10", value: 0.5, maximum: 1)!
    precondition(unit.seconds == 65 && unit.duration == 130)
    let full = MediaPosition.read(
      label: "Seek slider", description: "", value: 2174, maximum: 5437)!
    let advanced = MediaPosition.read(
      label: "Seek slider", description: "", value: 2175, maximum: 5437)!
    let first = PlayingTrack(full, at: 20, previous: nil)
    precondition(first.state(at: 20) == nil)
    let moving = PlayingTrack(advanced, at: 21, previous: first)
    precondition(moving.state(at: 21.5)?["position"] as? Double == 2175.5)
    precondition(moving.state(at: 24) == nil)
    precondition(PlayingTrack(advanced, at: 22, previous: moving).state(at: 22) == nil)
    precondition(PlayingTrack(unit, at: 22, previous: moving).state(at: 22) == nil)
    precondition(moving.destination(120, target: moving.id, latest: advanced, now: 21.2) == 120)
    precondition(moving.destination(120, target: "changed", latest: advanced, now: 21.2) == nil)
    precondition(moving.destination(120, target: moving.id, latest: unit, now: 21.2) == nil)
    precondition(moving.destination(6000, target: moving.id, latest: advanced, now: 21.2) == nil)
    precondition(moving.destination(-1, target: moving.id, latest: advanced, now: 21.2) == nil)
    precondition(moving.destination(500, target: moving.id, latest: advanced, now: 24) == nil)
    precondition(KeyboardInput.validText("Movie night 🎬\nनमस्ते"))
    precondition(KeyboardInput.validText(String(repeating: "🪴", count: 1024)))
    precondition(!KeyboardInput.validText(String(repeating: "🪴", count: 1025)))
    precondition(!KeyboardInput.validText("test\u{1b}"))
    precondition(!KeyboardInput.validText(""))
    precondition(KeyboardInput.keys.count == 18)
    precondition(
      KeyboardInput.keys["copy"]?.code == 8 && KeyboardInput.keys["copy"]?.flags == .maskCommand)
    precondition(
      KeyboardInput.keys["paste"]?.code == 9 && KeyboardInput.keys["paste"]?.needsField == true)
    precondition(KeyboardInput.keys["redo"]?.flags == [.maskCommand, .maskShift])
    precondition(KeyboardInput.keys["command"] == nil)
    print("PASS · Only moving timelines, fresh playback targets, seek bounds and Unicode drafts.")
  }
}
