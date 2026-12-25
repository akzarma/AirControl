import ApplicationServices
import AudioToolbox
import Cocoa
import CoreAudio
import IOKit.pwr_mgt

// Talk to the current audio device. Digital outputs may have no volume control.
struct Sound {
  let id: AudioDeviceID
  init() {
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultOutputDevice,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var device: AudioDeviceID = 0
    var n = UInt32(MemoryLayout.size(ofValue: device))
    let result = AudioObjectGetPropertyData(
      AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &n, &device)
    id = result == noErr ? device : 0
  }
  private func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(
      mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
      mElement: kAudioObjectPropertyElementMain)
  }
  private func writable(_ selector: AudioObjectPropertySelector) -> Bool {
    guard id != 0 else { return false }
    var a = address(selector)
    var flag: DarwinBoolean = false
    return AudioObjectHasProperty(id, &a) && AudioObjectIsPropertySettable(id, &a, &flag) == noErr
      && flag.boolValue
  }
  private var levelSelector: AudioObjectPropertySelector? {
    [kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioDevicePropertyVolumeScalar].first
    { writable($0) }
  }
  var level: Int? {
    guard let sel = levelSelector else { return nil }
    var a = address(sel)
    var value: Float32 = 0
    var n: UInt32 = 4
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &n, &value) == noErr, value.isFinite,
      (0...1).contains(value)
    else { return nil }
    return Int((value * 100).rounded())
  }
  var muted: Bool? {
    guard writable(kAudioDevicePropertyMute) else { return nil }
    var a = address(kAudioDevicePropertyMute)
    var value: UInt32 = 0
    var n: UInt32 = 4
    guard AudioObjectGetPropertyData(id, &a, 0, nil, &n, &value) == noErr else { return nil }
    return value != 0
  }
  func setLevel(_ value: Int) -> Bool {
    guard (0...100).contains(value), let sel = levelSelector else { return false }
    var v = Float32(value) / 100
    var a = address(sel)
    return AudioObjectSetPropertyData(id, &a, 0, nil, 4, &v) == noErr
  }
  func toggleMute() -> Bool {
    guard let old = muted else { return false }
    var v: UInt32 = old ? 0 : 1
    var a = address(kAudioDevicePropertyMute)
    return AudioObjectSetPropertyData(id, &a, 0, nil, 4, &v) == noErr
  }
}

final class Controls {
  let playback = Playback()
  private var awakeID = IOPMAssertionID(0)
  private var awakeUntil: Date?
  private var busyUntil: Double = 0
  private let mediaApps = Playback.standalonePlayers.union([
    "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome",
    "org.mozilla.firefox",
    "com.microsoft.edgemac", "company.thebrowser.Browser", "com.brave.Browser",
    "com.vivaldi.Vivaldi",
    "com.kagi.kagimacOS", "com.openai.atlas", "com.operasoftware.Opera", "app.zen-browser.zen",
  ])
  var awake: Int {
    if let until = awakeUntil { return max(0, Int(ceil(until.timeIntervalSinceNow))) }
    return 0
  }
  // Apple used this combined pane before separating Accessibility again in 27.3.
  static let accessPane: String = {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return version.majorVersion == 27 && version.minorVersion < 3
      ? "Device Control and Data Access" : "Accessibility"
  }()
  var permission: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }
  private var front: NSRunningApplication? {
    guard let app = NSWorkspace.shared.frontmostApplication,
      let bid = app.bundleIdentifier, mediaApps.contains(bid)
    else { return nil }
    return app
  }
  // Fast user switching alone is never permission to open a login display.
  var consoleLock: Bool? {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
      session["kCGSSessionOnConsoleKey"] as? Bool == true else { return nil }
    return session["CGSSessionScreenIsLocked"] as? Bool == true
  }
  var locked: Bool {
    consoleLock != false
  }
  func state() -> Fields {
    let sound = Sound()
    let front = self.front
    var result: Fields = [
      "permission": permission, "accessPane": Self.accessPane, "awake": awake, "locked": locked,
      "player": front?.localizedName ?? "",
    ]
    if permission && !locked {
      result["playback"] = playback.state(for: front)
      result["media"] = playback.media
    } else {
      playback.reset()
    }
    if let screen = Brightness() {
      result["brightness"] = screen.percent
      result["displayName"] = screen.label
    }
    if let level = sound.level { result["volume"] = level }
    if let mute = sound.muted { result["muted"] = mute }
    return result
  }
  func endAwake() {
    if awakeID != 0 {
      IOPMAssertionRelease(awakeID)
      awakeID = 0
    }
    awakeUntil = nil
  }
  func tick() {
    if awakeID != 0 && awake == 0 { endAwake() }
    playback.tick(permission && !locked ? front : nil)
  }
  private func stayOn(_ minutes: Int) -> String? {
    guard [0, 30, 60, 120, 180].contains(minutes) else { return "Unsupported timer." }
    endAwake()
    if minutes == 0 { return nil }
    let reason = "AirControl movie timer" as CFString
    let assertion = kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
    guard
      IOPMAssertionCreateWithName(
        assertion, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason, &awakeID) == kIOReturnSuccess
    else {
      awakeID = 0
      return "Couldn’t start the timer."
    }
    awakeUntil = Date().addingTimeInterval(Double(minutes) * 60)
    return nil
  }
  static func askPermission() {
    let option = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
    _ = AXIsProcessTrustedWithOptions([option: true] as CFDictionary)
    if let url = URL(
      string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    {
      NSWorkspace.shared.open(url)
    }
  }
  func run(_ msg: Message) -> String? {
    if locked { return "Mac locked. Unlock your Mac to continue." }
    if msg.pointer {
      guard permission else {
        return "Check AirControl in Privacy & Security → \(Self.accessPane) on your Mac."
      }
      if msg.op == "swipe" {
        guard let direction = msg.special, let shortcut = KeyboardInput.workspaceSwipes[direction]
        else { return "Unknown swipe direction." }
        return key(shortcut.code, flags: shortcut.flags)
      }
      if msg.op == "screenKey" {
        guard !inserting else { return "Wait for the text to appear." }
        guard let app = KeyboardInput.keyRecipient(screen: true) else { return KeyboardInput.protectedKeyboard }
        guard let stroke = KeyboardInput.screenStroke(msg) else { return "Unknown key." }
        return KeyboardInput.postKey(stroke.code, flags: stroke.flags, to: app.processIdentifier)
          ? nil : "Key unavailable."
      }
      return pointer(msg)
    }
    let sound = Sound()
    switch msg.op {
    case "brightness":
      guard let value = msg.value, let panel = Brightness(), panel.set(percent: value) else {
        return "Use the brightness controls on your display."
      }
      return nil
    case "volume":
      guard let v = msg.value, sound.setLevel(v) else {
        return "Use your TV or speaker to change volume."
      }
      return nil
    case "mute":
      return sound.toggleMute() ? nil : "Use your TV or speaker to mute."
    case "awake": return stayOn(msg.value ?? -1)
    default: break
    }
    guard permission else {
      return "Check AirControl in Privacy & Security → \(Self.accessPane) on your Mac."
    }
    let now = ProcessInfo.processInfo.systemUptime
    guard now >= busyUntil else { return "Try again in a moment." }
    busyUntil = now + 0.055
    switch msg.op {
    case "type":
      guard !inserting else { return "Wait for the text to appear." }
      if msg.keystrokes == true {
        guard let app = KeyboardInput.keyRecipient() else { return KeyboardInput.protectedKeyboard }
        guard msg.target == keyID, app.processIdentifier == keyApp?.processIdentifier else {
          return KeyboardInput.changed
        }
        guard let name = msg.special, let stroke = KeyboardInput.keys[name] else {
          return "Unknown key."
        }
        return KeyboardInput.postKey(stroke.code, flags: stroke.flags, to: app.processIdentifier)
          ? nil : "Key unavailable."
      }
      guard let destination = keyboardFocus, msg.target == keyboardID else {
        return KeyboardInput.changed
      }
      if msg.special == "pasteLast" && msg.text == nil {
        guard destination.editable, voiceFocus(msg.target)?() == true else {
          return KeyboardInput.changed
        }
        return WisprFlow.pasteLast()
      }
      return KeyboardInput.send(msg, to: destination)
    case "seek": return playback.seek(msg, in: front)
    case "play": return mediaKey(16)
    case "previous": return mediaKey(20)
    case "next": return mediaKey(19)
    case "lock":
      endAwake()
      return key(12, flags: [.maskCommand, .maskControl])
    case "left", "right", "up", "down", "select", "back", "full", "space":
      guard let active = front else {
        return "Bring a browser or media player to the front on your Mac."
      }
      if sensitiveFocus(active) { return "Close the dialog or leave the text field on your Mac." }
      guard active.isActive else { return "Player changed. Try again." }
      let keys: [String: CGKeyCode] = [
        "left": 123, "right": 124, "up": 126, "down": 125,
        "select": 36, "back": 53, "full": 3, "space": 49,
      ]
      guard let code = keys[msg.op] else { return "Unavailable." }
      return key(
        code, flags: msg.op == "full" ? [.maskCommand, .maskControl] : [],
        pid: active.processIdentifier)
    default: return "Unknown control."
    }
  }
  private var keyboardFocus: KeyboardInput.Focus?
  private var keyboardID = UUID().uuidString
  private var keyApp: NSRunningApplication?
  private var keyID = UUID().uuidString
  private var inserting = false

  func insertText(_ message: Message, granted: @escaping () -> Bool, finish: @escaping (String?) -> Void) {
    guard permission, !locked else { return finish(KeyboardInput.blocked) }
    guard message.special == nil, let text = message.text, KeyboardInput.validText(text) else {
      return finish("Send up to 4 KB of plain text.")
    }
    let now = ProcessInfo.processInfo.systemUptime
    guard !inserting, now >= busyUntil else { return finish("Try again in a moment.") }
    if message.op == "screenText" {
      guard let app = KeyboardInput.keyRecipient(screen: true) else { return finish(KeyboardInput.protectedKeyboard) }
      inserting = true
      busyUntil = now + 0.055
      KeyboardInput.typeKeys(text, to: app.processIdentifier, screen: true, allowed: { [weak self] in
        guard let self else { return false }
        return granted() && self.permission && !self.locked
      }) { [weak self] issue in
        self?.inserting = false
        finish(issue)
      }
      return
    }
    if message.keystrokes == true {
      guard let app = KeyboardInput.keyRecipient() else { return finish(KeyboardInput.protectedKeyboard) }
      guard message.target == keyID, app.processIdentifier == keyApp?.processIdentifier else {
        return finish(KeyboardInput.changed)
      }
      let target = keyID
      inserting = true
      busyUntil = now + 0.055
      let allowed = { [weak self] in
        guard let self else { return false }
        return granted() && self.keyID == target && self.permission && !self.locked
      }
      let complete: (String?) -> Void = { [weak self] issue in
        self?.inserting = false
        finish(issue)
      }
      // Keep confirmed insertion for editors that expose usable metadata.
      if let field = keyboardFocus, field.app == app, field.editable,
        let current = KeyboardInput.focus(in: app), current.matches(field) {
        let position = KeyboardInput.Position.read(field.field)
        if position.count != nil || position.selection != nil {
          KeyboardInput.insert(text, into: field, allowed: allowed, finish: complete)
          return
        }
      }
      KeyboardInput.typeKeys(text, to: app.processIdentifier, allowed: allowed, finish: complete)
      return
    }
    guard let destination = keyboardFocus, message.target == keyboardID else {
      return finish(KeyboardInput.changed)
    }
    inserting = true
    busyUntil = now + 0.055
    let target = keyboardID
    KeyboardInput.insert(text, into: destination, allowed: { [weak self] in
      guard let self else { return false }
      return granted() && self.keyboardID == target && self.permission && !self.locked
    }) { [weak self] issue in
      self?.inserting = false
      finish(issue)
    }
  }

  func keyboardTarget() -> Fields {
    guard permission, !locked else {
      keyboardFocus = nil
      keyApp = nil
      return ["error": "Check Mac permissions and unlock your Mac.", "keyTarget": ""]
    }
    let recipient = KeyboardInput.keyRecipient()
    if recipient != keyApp { keyID = UUID().uuidString }
    keyApp = recipient
    var result: Fields = ["keyTarget": recipient == nil ? "" : keyID]
    if let recipient { result["targetName"] = recipient.localizedName ?? "Mac" }
    else { result["keyError"] = KeyboardInput.protectedKeyboard }
    guard let app = KeyboardInput.active else {
      keyboardFocus = nil
      result["error"] = "Switch to a text field in a document or browser on your Mac."
      return result
    }
    let name = app.localizedName ?? "Mac"
    guard let focus = KeyboardInput.focus(in: app, requestEditor: true) else {
      keyboardFocus = nil
      result["targetName"] = name
      result["error"] = "Click a regular text field in " + name + ". Close any dialogs first."
      return result
    }
    if keyboardFocus?.matches(focus) != true { keyboardID = UUID().uuidString }
    keyboardFocus = focus
    result["target"] = keyboardID
    result["targetName"] = name
    result["editable"] = focus.editable
    return result
  }
  func voiceFocus(_ target: String?) -> (() -> Bool)? {
    guard permission, !locked, target == keyboardID, let field = keyboardFocus, field.editable
    else { return nil }
    return { [weak self] in
      guard let self, self.permission, !self.locked,
        let current = KeyboardInput.focus(in: field.app)
      else { return false }
      return field.matches(current) && current.editable
    }
  }
  private var lastClick: (time: Double, point: CGPoint)?
  private var drag: (source: CGEventSource, point: CGPoint)?
  private var cachedDisplays = [CGRect]()
  private var refreshDisplaysAt = 0.0
  func releaseMouse() {
    guard let drag else { return }
    self.drag = nil
    let up = CGEvent(mouseEventSource: drag.source, mouseType: .leftMouseUp,
      mouseCursorPosition: drag.point, mouseButton: .left)
    up?.flags = []
    up?.setIntegerValueField(.mouseEventClickState, value: 1)
    up?.post(tap: .cghidEventTap)
  }
  private func pointer(_ msg: Message) -> String? {
    let unavailable = "Pointer unavailable."
    let dragging = msg.op == "dragMove"
    if dragging, drag == nil { return unavailable }
    guard let current = dragging ? drag?.point : CGEvent(source: nil)?.location else { return unavailable }
    let now = ProcessInfo.processInfo.systemUptime
    let source = dragging ? drag?.source : CGEventSource(stateID: .privateState)
    if msg.op == "dragStart" {
      guard let source, let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
        mouseCursorPosition: current, mouseButton: .left) else { return unavailable }
      lastClick = nil
      drag = (source, current)
      down.flags = []
      down.setIntegerValueField(.mouseEventClickState, value: 1)
      down.post(tap: .cghidEventTap)
      return nil
    }
    if msg.op == "click" || msg.op == "secondary" {
      let right = msg.op == "secondary"
      let double =
        !right
        && lastClick.map {
          now - $0.time <= NSEvent.doubleClickInterval
            && hypot(current.x - $0.point.x, current.y - $0.point.y) < 5
        } == true
      lastClick = right || double ? nil : (now, current)
      let button: CGMouseButton = right ? .right : .left
      guard
        let down = CGEvent(
          mouseEventSource: source, mouseType: right ? .rightMouseDown : .leftMouseDown,
          mouseCursorPosition: current, mouseButton: button),
        let up = CGEvent(
          mouseEventSource: source, mouseType: right ? .rightMouseUp : .leftMouseUp,
          mouseCursorPosition: current, mouseButton: button)
      else { return unavailable }
      for event in [down, up] {
        event.flags = []
        event.setIntegerValueField(.mouseEventClickState, value: double ? 2 : 1)
        event.post(tap: .cghidEventTap)
      }
      return nil
    }
    guard let x = msg.x, let y = msg.y, (-512...512).contains(x), (-512...512).contains(y) else {
      return unavailable
    }
    if msg.op == "scroll" {
      guard
        let scroll = CGEvent(
          scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: Int32(y),
          wheel2: Int32(x), wheel3: 0)
      else { return unavailable }
      scroll.flags = []
      scroll.post(tap: .cghidEventTap)
      return nil
    }
    guard msg.op == "move" || dragging else { return unavailable }
    if dragging && x == 0 && y == 0 { return nil }
    if now >= refreshDisplaysAt {
      var ids = [CGDirectDisplayID](repeating: 0, count: 32)
      var count: UInt32 = 0
      guard CGGetActiveDisplayList(32, &ids, &count) == .success else { return unavailable }
      cachedDisplays = ids.prefix(Int(count)).map { CGDisplayBounds($0) }
      refreshDisplaysAt = now + 1
    }
    // Use the nearest visible display, including screens above or left of the main one.
    let target = CGPoint(x: current.x + CGFloat(x), y: current.y + CGFloat(y))
    func distance(_ p: CGPoint) -> CGFloat { hypot(p.x - target.x, p.y - target.y) }
    guard
      let dest = cachedDisplays.map({ r in
        CGPoint(
          x: min(max(target.x, r.minX), r.maxX - 1), y: min(max(target.y, r.minY), r.maxY - 1))
      }).min(by: { distance($0) < distance($1) }),
      let move = CGEvent(
        mouseEventSource: source, mouseType: dragging ? .leftMouseDragged : .mouseMoved, mouseCursorPosition: dest,
        mouseButton: .left)
    else { return unavailable }
    move.setIntegerValueField(.mouseEventDeltaX, value: Int64(dest.x - current.x))
    move.setIntegerValueField(.mouseEventDeltaY, value: Int64(dest.y - current.y))
    move.flags = []
    if dragging {
      move.setIntegerValueField(.mouseEventClickState, value: 1)
      drag?.point = dest
    }
    move.post(tap: .cghidEventTap)
    lastPointerDestination = dest
    return nil
  }
  private var lastPointerDestination: CGPoint?
  func cursorPosition(after message: Message) -> CGPoint? {
    if message.op == "dragMove" { return drag?.point }
    if message.op == "move" { return lastPointerDestination }
    return CGEvent(source: nil)?.location
  }

  private func sensitiveFocus(_ app: NSRunningApplication) -> Bool {
    let ax = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(ax, 0.07)
    func get(_ e: AXUIElement, _ attribute: String) -> CFTypeRef? {
      var result: CFTypeRef?
      guard AXUIElementCopyAttributeValue(e, attribute as CFString, &result) == .success else {
        return nil
      }
      return result
    }
    if let w = get(ax, kAXFocusedWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() {
      let window = w as! AXUIElement
      if get(window, kAXModalAttribute) as? Bool == true { return true }
      if let role = get(window, kAXSubroleAttribute) as? String,
        ["AXDialog", "AXSystemDialog"].contains(role)
      {
        return true
      }
      if let sheets = get(window, "AXSheets") as? [Any], !sheets.isEmpty { return true }
    }
    if let el = get(ax, kAXFocusedUIElementAttribute), CFGetTypeID(el) == AXUIElementGetTypeID() {
      let focus = el as! AXUIElement
      if let role = get(focus, kAXRoleAttribute) as? String,
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSheet"].contains(role)
      {
        return true
      }
    }
    return false
  }
  private func key(_ code: CGKeyCode, flags: CGEventFlags, pid: pid_t? = nil) -> String? {
    let source = CGEventSource(stateID: .privateState)
    for down in [true, false] {
      guard let ev = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else {
        return "Couldn’t send the shortcut."
      }
      ev.flags = flags
      if let pid { ev.postToPid(pid) } else { ev.post(tap: .cghidEventTap) }
    }
    return nil
  }
  // macOS auxiliary control events use IOKit media key types. These
  // synthesize the same play/pause toggle as the physical transport keys.
  private func mediaKey(_ type: Int) -> String? {
    for phase in [0xA, 0xB] {
      let flags = phase << 8
      let ev = NSEvent.otherEvent(
        with: .systemDefined, location: .zero,
        modifierFlags: .init(rawValue: UInt(flags)),
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: 0, context: nil, subtype: 8, data1: (type << 16) | flags, data2: -1)
      guard let cg = ev?.cgEvent else { return "Couldn’t send the media key." }
      cg.post(tap: .cghidEventTap)
    }
    return nil
  }
}
