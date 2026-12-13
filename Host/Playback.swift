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
  case inferred, playing, hiddenControls, buffering, paused, stopped
}

// A browser window by itself is not evidence of playback. Take skip support
// only from enabled player controls, independently of the timeline.
struct MediaButtons {
  var pause = false
  var play = false
  var previous = false
  var next = false

  mutating func observe(_ label: String, classes: Set<String>, native: Bool) {
    guard !classes.contains("ytp-button-disabled") else { return }
    let name = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let youtube = classes.contains("ytp-play-button")
    if classes.contains("ytp-prev-button") || ["previous track", "previous song", "previous video"].contains(name)
      || (native && name == "previous") { previous = true }
    if classes.contains("ytp-next-button") || ["next track", "next song", "next video"].contains(name)
      || (native && name == "next") { next = true }
    if (native || youtube) && ["pause", "pause (k)", "pause playback"].contains(name) { pause = true }
    if (native || youtube) && ["play", "play (k)", "resume", "resume playback"].contains(name) { play = true }
  }

  func state(motion: PlaybackMotion, moving: Bool, resumable: Bool) -> Fields? {
    if motion == .stopped { return nil }
    if motion == .paused || (motion == .inferred && play && !pause && resumable) {
      return resumable ? ["status": "paused"] : nil
    }
    guard moving || (motion == .inferred && pause && !play) else { return nil }
    return ["status": "playing", "previous": previous, "next": next]
  }
}

struct PlayingTrack {
  let position: MediaPosition
  let time: Double
  let id: String
  let rate: Double
  private let observed: Double
  fileprivate static let lifetime = 2.45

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
    if motion == .stopped || motion == .paused || motion == .buffering {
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
  static let standalonePlayers: Set<String> = [
    "com.apple.TV", "com.apple.Music", "com.apple.QuickTimePlayerX", "org.videolan.vlc",
    "com.colliderli.iina", "io.mpv", "com.spotify.client", "tv.plex.desktop",
    "com.amazon.PrimeVideo", "com.plexapp.plex",
  ]
  private struct Slider {
    let window: AXUIElement
    let element: AXUIElement
    let position: MediaPosition
    let writable: Bool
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
  // Collect buttons during the existing window search. Inspect their labels
  // on the playback queue with a separate time budget, after finding the track.
  private final class ButtonScan {
    var elements: [AXUIElement] = []
    var web = false
    func read(standalonePlayer: Bool) -> MediaButtons {
      var result = MediaButtons()
      let end = ProcessInfo.processInfo.systemUptime + 0.055
      for button in elements.prefix(96) {
        if ProcessInfo.processInfo.systemUptime >= end { break }
        guard let role = KeyboardInput.attribute(button, kAXRoleAttribute) as? String,
          role == kAXButtonRole || role == "AXLink",
          KeyboardInput.attribute(button, kAXEnabledAttribute) as? Bool != false
        else { continue }
        let classes = web ? YouTubePlayer.classes(button) : []
        let label = KeyboardInput.attribute(button, kAXDescriptionAttribute) as? String
          ?? KeyboardInput.attribute(button, kAXTitleAttribute) as? String ?? ""
        result.observe(label, classes: classes, native: standalonePlayer)
      }
      return result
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
  private var buttons: Fields?
  private var observedAt = 0.0
  var media: Fields? { now - observedAt < PlayingTrack.lifetime ? buttons : nil }
  private var generation = 0
  private var settlingUntil = 0.0
  private var now: Double { ProcessInfo.processInfo.systemUptime }

  func reset() {
    requestedUntil = 0
    settlingUntil = 0
    pid = nil
    slider = nil
    track = nil
    buttons = nil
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
    guard slider?.writable == true, media?["status"] as? String == "playing" else { return nil }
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
      let scan = ButtonScan()
      let result = Self.find(pid, previous: previous, requestWebArea: chrome && app.isActive, scan: scan)
      let actions = scan.read(standalonePlayer: Self.standalonePlayers.contains(app.bundleIdentifier ?? ""))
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
          let sameMedia = same && self.media != nil && previous?.position.duration == found.position.duration
          let resumable = found.position.seconds > 0 && (found.motion == .paused || sameMedia)
          self.buttons = actions.state(
            motion: found.motion, moving: self.track?.state(at: stamp) != nil, resumable: resumable)
          self.observedAt = stamp
        case .gap where self.track?.state(at: stamp) != nil:
          // A single missed poll does not refresh or invalidate an existing clock.
          break
        case .changed, .gap:
          self.slider = nil
          self.track = nil
          self.buttons = actions.state(motion: .inferred, moving: false, resumable: false)
          self.observedAt = stamp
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
      current.matches(slider), current.writable, current.motion != .stopped,
      current.motion != .paused, current.motion != .buffering,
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
        latest.matches(slider), latest.motion != .stopped, latest.motion != .paused,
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
    let canSeek = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable)
      == .success && writable.boolValue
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
      return Slider(window: window, element: element, position: position, writable: canSeek, youtube: player)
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
    return Slider(window: window, element: element, position: position, writable: canSeek, youtube: nil)
  }

  private static func find(
    _ pid: pid_t, previous: Slider?, requestWebArea: Bool = false, scan: ButtonScan? = nil
  ) -> Sample {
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
      if role == kAXButtonRole || role == "AXLink" { scan?.elements.append(el) }
      if role == kAXSliderRole, let found = read(el, window: window) {
        return .found(found)
      }
      guard containers.contains(role), queue.count < 460 else { continue }
      if role == "AXWebArea" {
        sawWeb = true
        scan?.web = true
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
          scan?.elements = controls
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
