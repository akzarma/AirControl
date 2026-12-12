import Foundation

// Pure value tests. No calls to a user's player, screen, keyboard or clipboard.
@main struct NativeChecks {
  static func main() {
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
    precondition(KeyboardInput.keys.count == 12)
    print("PASS · Only moving timelines, fresh playback targets, seek bounds and Unicode drafts.")
  }
}
