import ApplicationServices
import Cocoa

// Only a seekable media slider with a known duration is a candidate. Do not
// infer playback from a running app, a window title, or a generic progress bar.
struct MediaPosition {
  let value: Double
  let maximum: Double
  let duration: Double
  var seconds: Double { value / maximum * duration }

  static func read(label: String, description: String, value: Double, maximum: Double)
    -> MediaPosition?
  {
    guard maximum.isFinite, value.isFinite, maximum > 0, value >= 0, value < maximum else {
      return nil
    }
    let name = label.lowercased().replacingOccurrences(of: "_", with: " ")
    guard
      !["live", "volume", "brightness", "zoom", "speed", "buffer", "level"].contains(
        where: name.contains)
    else { return nil }
    let media = [
      "seek", "scrub", "playback position", "playback timeline", "movie time",
      "playhead", "track position", "playback progress", "player position", "media timeline",
      "elapsed time", "time slider", "playback time", "playbackposition", "progress scrubber",
    ].contains(where: name.contains)
    // Native players may supply a normalized value plus two accessible times.
    let clocks = description.split(whereSeparator: { !$0.isNumber && $0 != ":" }).compactMap {
      part -> Double? in
      let pieces = part.split(separator: ":").compactMap { Double($0) }
      guard (2...3).contains(pieces.count), pieces.dropFirst().allSatisfy({ $0 < 60 }) else {
        return nil
      }
      return pieces.reduce(0) { $0 * 60 + $1 }
    }
    let fraction = value / maximum
    var duration = maximum
    if clocks.count == 2, clocks[1] > clocks[0], abs(fraction * clocks[1] - clocks[0]) <= 2 {
      duration = clocks[1]
    } else {
      guard media else { return nil }
      // A bare 0...1 or 0...100 range could just be a percentage.
      if maximum == 100 && !description.localizedCaseInsensitiveContains("second") { return nil }
    }
    guard duration.isFinite, (2...86400).contains(duration) else { return nil }
    return MediaPosition(value: value, maximum: maximum, duration: duration)
  }
}

struct PlayingTrack {
  let position: MediaPosition
  let time: Double
  let id: String
  let rate: Double

  init(_ position: MediaPosition, at time: Double, previous: PlayingTrack?) {
    self.position = position
    self.time = time
    if let before = previous, before.rate > 0, time - before.time < 0.35,
      position.duration == before.position.duration && position.maximum == before.position.maximum,
      position.seconds >= before.position.seconds, position.seconds - before.position.seconds < 2
    {
      id = before.id
      rate = before.rate
    } else if let before = previous,
      before.position.duration == position.duration, before.position.maximum == position.maximum,
      (0.35...2.5).contains(time - before.time),
      (0.18...4.5).contains((position.seconds - before.position.seconds) / (time - before.time))
    {
      id = before.id
      let sample = (position.seconds - before.position.seconds) / (time - before.time)
      rate = (0.8...1.2).contains(sample) ? 1 : sample
    } else {
      id = UUID().uuidString
      rate = 0
    }
  }
  // Preserve an already confirmed session on a successful seek. Its next
  // real sample still has to advance for it to stay visible.
  init(confirmed track: PlayingTrack, afterSeek position: MediaPosition, at time: Double) {
    self.position = position
    self.time = time
    id = track.id
    rate = track.rate
  }
  func state(at now: Double) -> Fields? {
    let elapsed = now - time
    let seconds = position.seconds + elapsed * rate
    guard rate > 0, (0...1.7).contains(elapsed), seconds < position.duration else { return nil }
    return ["id": id, "duration": position.duration, "position": seconds, "rate": rate]
  }
  func destination(_ seconds: Int, target: String, latest: MediaPosition, now: Double) -> Double? {
    guard target == id, state(at: now) != nil, latest.duration == position.duration,
      latest.maximum == position.maximum, seconds >= 0, Double(seconds) <= latest.duration,
      latest.seconds >= position.seconds,
      latest.seconds - position.seconds <= (now - time) * 5 + 1.25
    else { return nil }
    return Double(seconds) / latest.duration * latest.maximum
  }
}

// AX reads stay off the pointer delivery queue. Look only at the focused
// window of an allowed foreground player, while a paired remote is polling.
// Discard all AX references when the app changes or the phone leaves.
final class Playback {
  private struct Slider {
    let window: AXUIElement
    let element: AXUIElement
    let position: MediaPosition
  }
  private let queue = DispatchQueue(label: "AirControl.playback", qos: .utility)
  private var requestedUntil = 0.0
  private var querying = false
  private var pid: pid_t?
  private var slider: Slider?
  private var track: PlayingTrack?
  private var generation = 0
  private var now: Double { ProcessInfo.processInfo.systemUptime }

  func reset() {
    requestedUntil = 0
    pid = nil
    slider = nil
    track = nil
    generation += 1
  }
  func state(for app: NSRunningApplication?) -> Fields? {
    guard let app, app.isActive else {
      reset()
      return nil
    }
    if pid != app.processIdentifier {
      reset()
      pid = app.processIdentifier
    }
    requestedUntil = now + 4.5
    return track?.state(at: now)
  }
  func tick(_ active: @autoclosure () -> NSRunningApplication?) {
    guard let pid else { return }
    guard now < requestedUntil, let app = active(), app.processIdentifier == pid, app.isActive
    else {
      reset()
      return
    }
    guard !querying else { return }
    querying = true
    let revision = generation
    queue.async {
      let found = Self.find(pid)
      let stamp = ProcessInfo.processInfo.systemUptime
      DispatchQueue.main.async {
        self.querying = false
        guard revision == self.generation, self.pid == pid, app.isActive else { return }
        guard let found else {
          self.slider = nil
          self.track = nil
          return
        }
        let same =
          self.slider.map { CFEqual($0.element, found.element) && CFEqual($0.window, found.window) }
          ?? false
        self.track = PlayingTrack(found.position, at: stamp, previous: same ? self.track : nil)
        self.slider = found
      }
    }
  }
  func seek(_ message: Message, in app: NSRunningApplication?) -> String? {
    let expired = "Playback changed. Wait for the timeline to reappear."
    guard let app, app.processIdentifier == pid, app.isActive,
      let slider, let track, let seconds = message.value, let target = message.target,
      track.id == target
    else { return expired }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.06)
    guard let window = KeyboardInput.element(root, kAXFocusedWindowAttribute),
      CFEqual(window, slider.window), Self.normal(window),
      let latest = Self.read(slider.element),
      let value = track.destination(seconds, target: target, latest: latest, now: now), app.isActive
    else {
      reset()
      return expired
    }
    let result = AXUIElementSetAttributeValue(
      slider.element, kAXValueAttribute as CFString, NSNumber(value: value))
    generation += 1
    guard result == .success else {
      reset()
      return "This player didn’t accept the new position."
    }
    let moved = MediaPosition(value: value, maximum: latest.maximum, duration: latest.duration)
    self.track = PlayingTrack(confirmed: track, afterSeek: moved, at: now)
    return nil
  }

  private static func normal(_ window: AXUIElement) -> Bool {
    KeyboardInput.attribute(window, kAXModalAttribute) as? Bool != true
      && !["AXDialog", "AXSystemDialog"].contains(
        KeyboardInput.attribute(window, kAXSubroleAttribute) as? String ?? "")
      && (KeyboardInput.attribute(window, "AXSheets") as? [Any])?.isEmpty != false
  }
  private static func read(_ element: AXUIElement) -> MediaPosition? {
    var writable: DarwinBoolean = false
    guard
      AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable) == .success,
      writable.boolValue
    else { return nil }
    func get(_ key: String) -> CFTypeRef? { KeyboardInput.attribute(element, key) }
    guard get(kAXRoleAttribute) as? String == kAXSliderRole,
      get(kAXEnabledAttribute) as? Bool != false,
      let value = get(kAXValueAttribute) as? NSNumber,
      let max = get(kAXMaxValueAttribute) as? NSNumber,
      (get(kAXMinValueAttribute) as? NSNumber)?.doubleValue == 0
    else { return nil }
    let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXIdentifierAttribute].compactMap {
      get($0) as? String
    }.joined(separator: " ")
    return MediaPosition.read(
      label: label, description: get(kAXValueDescriptionAttribute) as? String ?? "",
      value: value.doubleValue, maximum: max.doubleValue)
  }

  private static func find(_ pid: pid_t) -> Slider? {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.055)
    guard let window = KeyboardInput.element(root, kAXFocusedWindowAttribute), normal(window) else {
      return nil
    }
    let end = ProcessInfo.processInfo.systemUptime + 0.13
    // Bound tree work. Skip text, tables and lists. WebKit and Chromium
    // can return web controls without traversing page text.
    let containers: Set<String> = [
      "AXWindow", "AXGroup", "AXToolbar", "AXSplitGroup", "AXScrollArea", "AXWebArea", "AXTabGroup",
      "AXLayoutArea", "AXPlayer", "AXGenericElement", "AXSection", "AXContentList",
    ]
    var queue = [window]
    var index = 0
    while index < queue.count && index < 380 && ProcessInfo.processInfo.systemUptime < end {
      let el = queue[index]
      index += 1
      guard let role = KeyboardInput.attribute(el, kAXRoleAttribute) as? String else { continue }
      if role == kAXSliderRole, let position = read(el) {
        return Slider(window: window, element: el, position: position)
      }
      guard containers.contains(role), queue.count < 460 else { continue }
      if role == "AXWebArea" {
        let query: [String: Any] = [
          "AXSearchKey": "AXControlSearchKey", "AXResultsLimit": 96, "AXVisibleOnly": true,
          "AXDirection": "AXDirectionNext",
        ]
        var result: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(
          el, "AXUIElementsForSearchPredicate" as CFString, query as CFDictionary, &result)
          == .success,
          let controls = result as? [AXUIElement]
        {
          for item in controls.prefix(96) where ProcessInfo.processInfo.systemUptime < end {
            if KeyboardInput.attribute(item, kAXRoleAttribute) as? String == kAXSliderRole,
              let position = read(item)
            {
              return Slider(window: window, element: item, position: position)
            }
          }
        }
      }
      var items: CFArray?
      if AXUIElementCopyAttributeValues(el, kAXChildrenAttribute as CFString, 0, 48, &items)
        == .success,
        let children = items as? [AXUIElement]
      {
        queue.append(contentsOf: children)
      }
    }
    return nil
  }
}
