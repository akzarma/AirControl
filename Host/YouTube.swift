import ApplicationServices
import Cocoa

// In Chrome the YouTube slider can expose spoken times and a zero AXMaxValue.
// Its last timestamp stops changing while the player controls are hidden.
struct YouTubePlayer {
  let container: AXUIElement
  let page: AXUIElement
  let video: Int
  let motion: PlaybackMotion

  static func motion(_ classes: Set<String>) -> PlaybackMotion {
    guard classes.isDisjoint(with: [
        "unstarted-mode", "ended-mode",
        "ad-showing", "ad-interrupting", "ytp-ad-player-overlay", "ytp-live", "ytp-live-stream",
      ])
    else { return .stopped }
    if classes.contains("paused-mode") { return .paused }
    guard classes.contains("playing-mode") else { return .stopped }
    if classes.contains("buffering-mode") { return .buffering }
    return classes.contains("ytp-autohide") ? .hiddenControls : .playing
  }

  static func position(_ text: String) -> MediaPosition? {
    func clock(_ part: String) -> Double? {
      let tokens = part.split(whereSeparator: { $0.isWhitespace || $0 == "," })
      if tokens.count == 1 {
        let parts = tokens[0].split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var time = 0.0
        for (i, part) in parts.enumerated() {
          guard let n = Int(part), n >= 0, i == 0 || n < 60 else { return nil }
          time = time * 60 + Double(n)
        }
        return time
      }
      guard !tokens.isEmpty, tokens.count.isMultiple(of: 2) else { return nil }
      var seconds = 0.0
      var previous = 86400.0
      for i in stride(from: 0, to: tokens.count, by: 2) {
        let unit: Double
        switch tokens[i + 1] {
        case "hour", "hours": unit = 3600
        case "minute", "minutes": unit = 60
        case "second", "seconds": unit = 1
        default: return nil
        }
        guard unit < previous, let n = Int(tokens[i]), n >= 0, i == 0 || n < 60 else { return nil }
        previous = unit
        seconds += unit * Double(n)
      }
      return seconds
    }
    let times = text.lowercased().replacingOccurrences(of: " of ", with: "/")
      .components(separatedBy: "/")
    guard times.count == 2, let duration = clock(times[1]), (2...86400).contains(duration),
      let value = clock(times[0]), value < duration
    else { return nil }
    return MediaPosition(value: value, maximum: duration, duration: duration)
  }

  static func classes(_ el: AXUIElement) -> Set<String> {
    Set(KeyboardInput.attribute(el, "AXDOMClassList") as? [String] ?? [])
  }

  init?(slider: AXUIElement) {
    var ancestor = slider
    var player: AXUIElement?
    var state: PlaybackMotion = .stopped
    for _ in 0..<22 {
      guard let parent = KeyboardInput.element(ancestor, kAXParentAttribute) else { return nil }
      ancestor = parent
      if player == nil {
        let names = Self.classes(parent)
        if names.contains("html5-video-player") {
          player = parent
          state = Self.motion(names)
        }
      } else if KeyboardInput.attribute(parent, kAXRoleAttribute) as? String == "AXWebArea" {
        break
      }
    }
    // Only the current video identity matters. Keep no page URL or title.
    guard let player, KeyboardInput.attribute(ancestor, kAXRoleAttribute) as? String == "AXWebArea",
      let url = KeyboardInput.attribute(ancestor, kAXURLAttribute) as? URL,
      url.scheme == "https", let host = url.host,
      ["www.youtube.com", "youtube.com", "m.youtube.com", "www.youtube-nocookie.com"].contains(host)
    else { return nil }
    let item = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
      .first(where: { $0.name == "v" })?.value
    video = (item ?? url.path).hashValue
    container = player
    page = ancestor
    motion = state
  }

  // When a long jump is needed, use the player's own 0…9 shortcuts. Avoid
  // writing into the address bar, comments, search or any other focused field.
  func jump(_ digit: Int, in app: NSRunningApplication, slider: AXUIElement) -> Bool {
    let codes: [CGKeyCode] = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
    guard codes.indices.contains(digit), app.bundleIdentifier == "com.google.Chrome" else {
      return false
    }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.06)
    guard let focused = KeyboardInput.element(root, kAXFocusedUIElementAttribute),
      CFEqual(focused, container) || CFEqual(focused, page) || CFEqual(focused, slider),
      let source = CGEventSource(stateID: .privateState),
      let down = CGEvent(keyboardEventSource: source, virtualKey: codes[digit], keyDown: true),
      let up = CGEvent(keyboardEventSource: source, virtualKey: codes[digit], keyDown: false),
      app.isActive
    else { return false }
    down.flags = []
    up.flags = []
    down.postToPid(app.processIdentifier)
    up.postToPid(app.processIdentifier)
    return true
  }

  // Chrome accepts an AXValue write on this custom control but YouTube
  // ignores it. The slider's native accessibility actions move five seconds.
  static func step(_ count: Int, slider: AXUIElement, in app: NSRunningApplication) -> Bool {
    guard abs(count) <= 120 else { return false }
    let action = (count > 0 ? kAXIncrementAction : kAXDecrementAction) as CFString
    for _ in 0..<abs(count) {
      guard app.isActive, AXUIElementPerformAction(slider, action) == .success else { return false }
    }
    return true
  }
}
