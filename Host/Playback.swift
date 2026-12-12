import ApplicationServices
import Cocoa

// Only a seekable media slider with a known duration is a candidate. Do not
// infer playback from a running app, a window title, or a generic progress bar.
struct MediaPosition {
  let value: Double
  let maximum: Double
  let duration: Double
  var seconds: Double { maximum == duration ? value : value / maximum * duration }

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

enum PlaybackMotion {
  case inferred, playing, hiddenControls, buffering, stopped
}

struct PlayingTrack {
  let position: MediaPosition
  let time: Double
  let id: String
  let rate: Double
  private let observed: Double
  private static let lifetime = 2.45

  init(
    _ position: MediaPosition, at now: Double, previous: PlayingTrack?,
    motion: PlaybackMotion = .inferred
  ) {
    let same = previous.flatMap { before -> PlayingTrack? in
      guard before.position.duration == position.duration,
        before.position.maximum == position.maximum,
        (0...Self.lifetime).contains(now - before.observed)
      else { return nil }
      return before
    }
    // Don't renew an inferred timeline on duplicate whole seconds. One late
    // or repeated poll is fine, but a paused player must actually expire.
    if let before = same,
      motion == .buffering || (motion == .inferred && position.seconds == before.position.seconds),
      before.rate > 0
    {
      self = before
      return
    }
    self.observed = now
    if motion == .hiddenControls, let before = same, before.rate > 0,
      position.seconds == before.position.seconds
    {
      // The player explicitly confirmed playback. Keep the last clock anchor
      // rather than starting over from the frozen label on every poll.
      self.position = before.position
      time = before.time
      id = before.id
      rate = before.rate
      return
    }
    self.position = position
    time = now
    if motion == .stopped || motion == .buffering {
      id = UUID().uuidString
      rate = 0
    } else if motion != .inferred {
      // YouTube has an explicit playing signal even when it has stopped
      // repainting the overlay. Correct the estimate as soon as it returns.
      id = same.flatMap { $0.rate > 0 ? $0.id : nil } ?? UUID().uuidString
      rate = 1
    } else if let before = same, before.rate > 0, now - before.time < 0.35,
      position.seconds >= before.position.seconds, position.seconds - before.position.seconds < 2
    {
      id = before.id
      rate = before.rate
    } else if let before = same, (0.35...Self.lifetime).contains(now - before.time),
      (0.18...4.5).contains((position.seconds - before.position.seconds) / (now - before.time))
    {
      id = before.id
      let sample = (position.seconds - before.position.seconds) / (now - before.time)
      rate = (0.8...1.2).contains(sample) ? 1 : sample
    } else {
      id = UUID().uuidString
      rate = 0
    }
  }

  init(confirmed track: PlayingTrack, afterSeek position: MediaPosition, at time: Double) {
    self.position = position
    self.time = time
    observed = time
    id = track.id
    rate = track.rate
  }
  func state(at now: Double) -> Fields? {
    let seconds = position.seconds + (now - time) * rate
    guard rate > 0, (0...Self.lifetime).contains(now - observed), seconds < position.duration else {
      return nil
    }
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
    let youtube: YouTubePlayer?
    var motion: PlaybackMotion { youtube?.motion ?? .inferred }
    func matches(_ old: Slider) -> Bool {
      guard CFEqual(window, old.window), CFEqual(element, old.element) else { return false }
      switch (youtube, old.youtube) {
      case (nil, nil): return true
      case (let current?, let previous?):
        return current.video == previous.video && CFEqual(current.page, previous.page)
          && CFEqual(current.container, previous.container)
      default: return false
      }
    }
  }
  private enum Sample {
    case found(Slider)
    case gap, changed
  }
  private let queue = DispatchQueue(label: "AirControl.playback", qos: .utility)
  private var requestedUntil = 0.0
  private var querying = false
  private var pid: pid_t?
  private var slider: Slider?
  private var track: PlayingTrack?
  private var generation = 0
  private var settlingUntil = 0.0
  private var now: Double { ProcessInfo.processInfo.systemUptime }

  func reset() {
    requestedUntil = 0
    settlingUntil = 0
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
    guard !querying, now >= settlingUntil else { return }
    querying = true
    let revision = generation
    let previous = slider
    let chrome = app.bundleIdentifier == "com.google.Chrome"
    queue.async {
      let result = Self.find(pid, previous: previous, requestWebArea: chrome && app.isActive)
      let stamp = ProcessInfo.processInfo.systemUptime
      DispatchQueue.main.async {
        self.querying = false
        guard revision == self.generation, self.pid == pid, app.isActive else { return }
        switch result {
        case .found(let found):
          let same = previous.map(found.matches) ?? false
          self.track = PlayingTrack(
            found.position, at: stamp, previous: same ? self.track : nil, motion: found.motion)
          self.slider = found
        case .gap where self.track?.state(at: stamp) != nil:
          // A single missed poll does not refresh or invalidate an existing clock.
          break
        case .changed, .gap:
          self.slider = nil
          self.track = nil
        }
      }
    }
  }
  func seek(_ message: Message, in app: NSRunningApplication?) -> String? {
    let expired = "Playback changed. Wait for the timeline to reappear."
    guard let app, app.processIdentifier == pid, app.isActive,
      let slider, let track, let seconds = message.value, let target = message.target,
      track.id == target
    else { return expired }
    // Re-find the slider in the selected tab before acting. A cached AX
    // element alone can outlive a tab switch in the same browser window.
    guard case .found(let current) = Self.find(app.processIdentifier, previous: slider),
      current.matches(slider), current.motion != .stopped, current.motion != .buffering,
      app.isActive,
      let value = track.destination(seconds, target: target, latest: current.position, now: now)
    else {
      reset()
      return expired
    }
    let latest = current.position
    generation += 1
    if let youtube = current.youtube {
      let goal = Double(seconds)
      let delta = goal - latest.seconds
      let digit = min(9, Int((10 * goal / latest.duration).rounded()))
      let anchor = Double(digit) * latest.duration / 10
      // An auto-hidden timestamp can be arbitrarily old. Establish a known
      // position first, then refine it against a fresh, visible reading.
      if current.motion == .hiddenControls || abs(delta) > 90,
        abs(goal - anchor) <= 600, youtube.jump(digit, in: app, slider: current.element)
      {
        settlingUntil = now + 0.70
        refine(goal, from: anchor, slider: current, app: app, revision: generation)
      } else {
        guard current.motion != .hiddenControls,
          YouTubePlayer.step(Int((delta / 5).rounded()), slider: current.element, in: app)
        else { return "Focus the YouTube player on your Mac and try again." }
      }
    } else {
      let result = AXUIElementSetAttributeValue(
        current.element, kAXValueAttribute as CFString, NSNumber(value: value))
      guard result == .success else {
        reset()
        return "This player didn’t accept the new position."
      }
    }
    settlingUntil = max(settlingUntil, now + 0.22)
    let moved = MediaPosition(value: value, maximum: latest.maximum, duration: latest.duration)
    self.track = PlayingTrack(confirmed: track, afterSeek: moved, at: now)
    return nil
  }

  // Keep the pointer queue free while Chrome updates the playhead. If
  // another seek, tab, window or video intervenes, never send the follow-up.
  private func refine(
    _ goal: Double, from anchor: Double, slider: Slider,
    app: NSRunningApplication, revision: Int
  ) {
    let pid = app.processIdentifier
    queue.asyncAfter(deadline: .now() + 0.10) { [weak self] in
      guard app.isActive, case .found(let latest) = Self.find(pid, previous: slider),
        latest.matches(slider), latest.motion != .stopped,
        latest.position.duration == slider.position.duration
      else { return }
      DispatchQueue.main.async {
        guard let self, self.generation == revision, self.pid == pid,
          self.now < self.settlingUntil, app.isActive
        else { return }
        guard latest.motion == .playing, abs(latest.position.seconds - anchor) <= 3 else {
          // Do not act on the frozen, pre-jump timestamp or while buffering.
          if self.now + 0.13 < self.settlingUntil {
            self.refine(goal, from: anchor, slider: slider, app: app, revision: revision)
          }
          return
        }
        let steps = Int(((goal - latest.position.seconds) / 5).rounded())
        _ = YouTubePlayer.step(steps, slider: latest.element, in: app)
      }
    }
  }

  private static func normal(_ window: AXUIElement) -> Bool {
    KeyboardInput.attribute(window, kAXModalAttribute) as? Bool != true
      && !["AXDialog", "AXSystemDialog"].contains(
        KeyboardInput.attribute(window, kAXSubroleAttribute) as? String ?? "")
      && (KeyboardInput.attribute(window, "AXSheets") as? [Any])?.isEmpty != false
  }
  private static func read(_ element: AXUIElement, window: AXUIElement) -> Slider? {
    var writable: DarwinBoolean = false
    guard
      AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable) == .success,
      writable.boolValue
    else { return nil }
    func get(_ key: String) -> CFTypeRef? { KeyboardInput.attribute(element, key) }
    guard get(kAXRoleAttribute) as? String == kAXSliderRole,
      get(kAXEnabledAttribute) as? Bool != false
    else { return nil }
    let description = get(kAXValueDescriptionAttribute) as? String ?? ""
    if YouTubePlayer.classes(element).contains("ytp-progress-bar"),
      let player = YouTubePlayer(slider: element),
      let position = YouTubePlayer.position(description)
        ?? YouTubePlayer.position(get(kAXValueAttribute) as? String ?? "")
    {
      return Slider(window: window, element: element, position: position, youtube: player)
    }
    guard let value = get(kAXValueAttribute) as? NSNumber,
      let max = get(kAXMaxValueAttribute) as? NSNumber,
      (get(kAXMinValueAttribute) as? NSNumber)?.doubleValue == 0
    else { return nil }
    let label = [kAXDescriptionAttribute, kAXTitleAttribute, kAXIdentifierAttribute].compactMap {
      get($0) as? String
    }.joined(separator: " ")
    guard
      let position = MediaPosition.read(
        label: label, description: description, value: value.doubleValue, maximum: max.doubleValue)
    else { return nil }
    return Slider(window: window, element: element, position: position, youtube: nil)
  }

  private static func find(_ pid: pid_t, previous: Slider?, requestWebArea: Bool = false) -> Sample
  {
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.055)
    guard let window = KeyboardInput.element(root, kAXFocusedWindowAttribute), normal(window) else {
      return .changed
    }
    var sawWeb = false
    var sameWindow = previous.map { CFEqual($0.window, window) } ?? false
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
      if role == kAXSliderRole, let found = read(el, window: window) {
        return .found(found)
      }
      guard containers.contains(role), queue.count < 460 else { continue }
      if role == "AXWebArea" {
        sawWeb = true
        if let page = previous?.youtube?.page, !CFEqual(page, el) { sameWindow = false }
        let query: [String: Any] = [
          "AXSearchKey": "AXControlSearchKey", "AXResultsLimit": 96, "AXVisibleOnly": false,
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
              let found = read(item, window: window)
            {
              return .found(found)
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
    // Chrome sometimes exposes only browser chrome to a newly attached
    // client. Request its web accessibility tree on demand. It may take
    // several ticks to arrive. Never turn it off for another AX client.
    if requestWebArea, !sawWeb,
      KeyboardInput.attribute(root, "AXEnhancedUserInterface") as? Bool == false
    {
      AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
    }
    return sameWindow ? .gap : .changed
  }
}
