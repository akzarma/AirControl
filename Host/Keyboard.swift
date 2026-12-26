import ApplicationServices
import Carbon.HIToolbox
import Cocoa

// The phone chooses a named action. Key codes and modifiers are local constants.
// Copy and Paste use the Mac's normal Edit commands. No clipboard data crosses
// the network or passes through AirControl.
enum KeyboardInput {
  struct Stroke {
    let code: CGKeyCode
    let flags: CGEventFlags
    let needsField: Bool
    init(_ code: CGKeyCode, _ flags: CGEventFlags = [], editing: Bool = false) {
      self.code = code
      self.flags = flags
      self.needsField = editing
    }
  }
  static let keys: [String: Stroke] = [
    "escape": Stroke(53), "tab": Stroke(48), "return": Stroke(36, editing: true),
    "backspace": Stroke(51, editing: true), "delete": Stroke(117, editing: true),
    "space": Stroke(49, editing: true),
    "left": Stroke(123), "right": Stroke(124), "up": Stroke(126), "down": Stroke(125),
    "home": Stroke(115), "end": Stroke(119),
    "copy": Stroke(8, .maskCommand), "paste": Stroke(9, .maskCommand, editing: true),
    "cut": Stroke(7, .maskCommand, editing: true), "selectAll": Stroke(0, .maskCommand),
    "undo": Stroke(6, .maskCommand, editing: true),
    "redo": Stroke(6, [.maskCommand, .maskShift], editing: true),
  ]
  // A swipe moves the current desktop with the fingers, revealing its neighbor.
  private static let workspaceModifiers: CGEventFlags = [.maskControl, .maskNumericPad]
  static let workspaceSwipes: [String: Stroke] = [
    "left": Stroke(CGKeyCode(kVK_RightArrow), workspaceModifiers),
    "right": Stroke(CGKeyCode(kVK_LeftArrow), workspaceModifiers),
    "up": Stroke(CGKeyCode(kVK_UpArrow), workspaceModifiers),
    "down": Stroke(CGKeyCode(kVK_DownArrow), workspaceModifiers),
  ]
  // Ordinary document windows do not need the app to be on a list of
  // editors. Exclude this app, system prompts and shell windows.
  static func accepts(_ app: NSRunningApplication) -> Bool {
    guard app.isActive, !app.isTerminated, app.processIdentifier != getpid(),
      let bundle = app.bundleIdentifier?.lowercased(),
      app.activationPolicy == .regular || bundle == "com.apple.spotlight"
    else { return false }
    return ![
      "com.apple.terminal", "com.googlecode.iterm2", "com.apple.systempreferences",
      "com.apple.securityagent", "com.apple.passwords", "com.apple.keychainaccess",
      "com.mitchellh.ghostty", "dev.warp.warp-stable", "org.alacritty", "net.kovidgoyal.kitty",
      "com.github.wez.wezterm", "com.1password.1password", "com.bitwarden.desktop",
    ].contains(bundle)
  }

  static var active: NSRunningApplication? {
    if let app = NSWorkspace.shared.frontmostApplication, accepts(app) { return app }
    if let root = element(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute) {
      var pid: pid_t = 0
      if AXUIElementGetPid(root, &pid) == .success,
        let app = NSRunningApplication(processIdentifier: pid),
        accepts(app)
      {
        return app
      }
    }
    return nil
  }

  static func validText(_ text: String) -> Bool {
    !text.isEmpty && text.utf8.count <= 4096
      && text.unicodeScalars.allSatisfy {
        !CharacterSet.controlCharacters.contains($0) || $0 == "\n" || $0 == "\t" || $0 == "\u{200D}"
      }
  }
  static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
      return nil
    }
    return value
  }
  static func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = attribute(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID() else {
      return nil
    }
    return (value as! AXUIElement)
  }
  static func protected(_ field: AXUIElement) -> Bool {
    attribute(field, kAXSubroleAttribute) as? String == "AXSecureTextField"
      || attribute(field, "AXProtectedContent") as? Bool == true
  }
  static func editable(_ field: AXUIElement) -> Bool {
    guard !protected(field), attribute(field, kAXEnabledAttribute) as? Bool != false,
      let role = attribute(field, kAXRoleAttribute) as? String
    else { return false }
    if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) { return true }
    if attribute(field, "AXEditable") as? Bool == true { return true }
    var writable: DarwinBoolean = false
    return AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable)
      == .success && writable.boolValue
  }

  struct Focus {
    let app: NSRunningApplication
    let window: AXUIElement
    let field: AXUIElement
    var editable: Bool { KeyboardInput.editable(field) }
    func matches(_ other: Focus) -> Bool {
      app.processIdentifier == other.app.processIdentifier && CFEqual(window, other.window)
        && CFEqual(field, other.field)
    }
  }
  static let noField = "Click a text field on your Mac."
  static let changed = "The destination changed. Check the app and try again."
  static let blocked = "Unavailable in secure fields or dialogs."
  static let protectedKeyboard = "This Mac prompt requires local keyboard input."

  // Ordinary keystrokes need an active app, even when it exposes no editor
  // through Accessibility. Leave secure input to macOS.
  static func keyRecipient(screen: Bool = false) -> NSRunningApplication? {
    guard !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication,
      app.isActive, !app.isTerminated, app.processIdentifier != getpid()
    else { return nil }
    if screen {
      let bundle = app.bundleIdentifier?.lowercased()
      guard app.activationPolicy == .regular || bundle == "com.apple.spotlight",
        !["com.apple.securityagent", "com.apple.loginwindow"].contains(bundle)
      else { return nil }
    } else if !accepts(app) { return nil }
    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.08)
    if let field = element(system, kAXFocusedUIElementAttribute) {
      var pid: pid_t = 0
      guard AXUIElementGetPid(field, &pid) == .success,
        pid == app.processIdentifier, !protected(field)
      else { return nil }
    }
    return app
  }

  static func postKey(_ code: CGKeyCode, flags: CGEventFlags = [], text: [UniChar] = [],
    to pid: pid_t
  ) -> Bool {
    let source = CGEventSource(stateID: .privateState)
    guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
      let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
    else { return false }
    down.flags = flags
    up.flags = flags
    if !text.isEmpty {
      text.withUnsafeBufferPointer {
        down.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
      }
    }
    down.postToPid(pid)
    up.postToPid(pid)
    return true
  }

  static func typeKeys(_ text: String, to pid: pid_t, screen: Bool = false, allowed: @escaping () -> Bool,
    finish: @escaping (String?) -> Void
  ) {
    guard let chunks = packets(text), !chunks.isEmpty else {
      return finish("Try shorter text without a leading line break or tab.")
    }
    func send(_ index: Int) {
      guard allowed(), keyRecipient(screen: screen)?.processIdentifier == pid else { return finish(unconfirmed) }
      guard postKey(0, text: chunks[index], to: pid) else { return finish(unconfirmed) }
      if index + 1 == chunks.count { return finish(nil) }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { send(index + 1) }
    }
    send(0)
  }
  static func screenStroke(_ message: Message) -> Stroke? {
    if let name = message.special { return message.keyCode == nil ? keys[name] : nil }
    guard let code = message.keyCode, (0...126).contains(code),
      let modifiers = message.keyModifiers, (0...15).contains(modifiers)
    else { return nil }
    var flags = CGEventFlags()
    if modifiers & 1 != 0 { flags.insert(.maskShift) }
    if modifiers & 2 != 0 { flags.insert(.maskControl) }
    if modifiers & 4 != 0 { flags.insert(.maskAlternate) }
    if modifiers & 8 != 0 { flags.insert(.maskCommand) }
    return Stroke(CGKeyCode(code), flags)
  }

  static func focus(in app: NSRunningApplication, requestEditor: Bool = false) -> Focus? {
    guard accepts(app), !IsSecureEventInputEnabled() else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.08)
    // Electron may expose only its window until an assistive client asks for
    // the web tree. Do this on target discovery, never during a pending edit.
    if requestEditor, attribute(root, "AXManualAccessibility") as? Bool == false {
      AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
    guard
      let window = element(root, kAXFocusedWindowAttribute)
        ?? element(root, kAXMainWindowAttribute),
      attribute(window, kAXModalAttribute) as? Bool != true,
      !["AXDialog", "AXSystemDialog"].contains(
        attribute(window, kAXSubroleAttribute) as? String ?? ""),
      (attribute(window, "AXSheets") as? [Any])?.isEmpty != false,
      let field = element(root, kAXFocusedUIElementAttribute)
        ?? element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute),
      !protected(field)
    else { return nil }
    var pid: pid_t = 0
    guard AXUIElementGetPid(field, &pid) == .success, pid == app.processIdentifier else {
      return nil
    }
    if let owner = element(field, kAXWindowAttribute), !CFEqual(window, owner) { return nil }
    return Focus(app: app, window: window, field: field)
  }

  // Collect only process and focus metadata. Never inspect existing text.
  static func send(_ message: Message, to destination: Focus) -> String? {
    let app = destination.app
    let pid = app.processIdentifier
    let field = destination.field
    guard !IsSecureEventInputEnabled(), !protected(field) else { return blocked }
    guard let current = focus(in: app), current.matches(destination) else { return changed }
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.08)
    func stillFocused() -> Bool {
      guard app.isActive, !IsSecureEventInputEnabled(),
        let focused =
          element(root, kAXFocusedUIElementAttribute)
          ?? element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute)
      else { return false }
      return CFEqual(focused, field)
    }
    if message.special == "clearAll", message.text == nil, message.confirmation != nil {
      guard destination.editable, stillFocused() else { return changed }
      // Avoid a timed Select All + Delete sequence, which can land in two different
      // apps. Send one accessibility edit to the specific confirmed field.
      var canSet: DarwinBoolean = false
      if AXUIElementIsAttributeSettable(field, kAXValueAttribute as CFString, &canSet) == .success,
        canSet.boolValue, stillFocused()
      {
        let result = AXUIElementSetAttributeValue(
          field, kAXValueAttribute as CFString, "" as CFString)
        return result == .success ? nil : "This field doesn’t support Clear All."
      }
      guard let length = attribute(field, kAXNumberOfCharactersAttribute) as? Int, length >= 0,
        AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &canSet)
          == .success, canSet.boolValue
      else { return "This field doesn’t support Clear All." }
      var range = CFRange(location: 0, length: length)
      guard let selection = AXValueCreate(.cfRange, &range), stillFocused(),
        AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, selection)
          == .success,
        stillFocused(),
        AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, "" as CFString)
          == .success
      else { return "Couldn’t clear the field. Check your Mac." }
      return nil
    }
    if let special = message.special, message.text == nil, let stroke = keys[special] {
      guard !stroke.needsField || destination.editable else { return noField }
      guard let down = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: stroke.code, keyDown: false)
      else { return "Key unavailable." }
      down.flags = stroke.flags
      up.flags = stroke.flags
      guard stillFocused() else { return changed }
      down.postToPid(pid)
      up.postToPid(pid)
      return nil
    }
    return "Unknown key."
  }

  // A successful AX write can be a no-op in both WebKit and Chromium. Walk the
  // ancestors so embedded web editors get the same treatment as browser tabs.
  static func inWebArea(_ field: AXUIElement) -> Bool {
    var node: AXUIElement? = field
    for _ in 0..<40 {
      guard let current = node,
        let role = attribute(current, kAXRoleAttribute) as? String,
        role != kAXWindowRole, role != kAXApplicationRole
      else { return false }
      if role == "AXWebArea" { return true }
      node = element(current, kAXParentAttribute)
    }
    return false
  }

  // Only query lengths and selection offsets. Never read the field's contents.
  struct Position {
    let count: Int?
    let selection: CFRange?

    static func read(_ field: AXUIElement) -> Position {
      let count = attribute(field, kAXNumberOfCharactersAttribute) as? Int
      var range = CFRange()
      if let raw = attribute(field, kAXSelectedTextRangeAttribute),
        CFGetTypeID(raw) == AXValueGetTypeID(),
        AXValueGetValue(raw as! AXValue, .cfRange, &range),
        range.location >= 0, range.length >= 0
      {
        return Position(count: count, selection: range)
      }
      return Position(count: count, selection: nil)
    }

    func confirms(_ after: Position, units: Int) -> Bool {
      if let count, let end = after.count {
        let removed = selection?.length ?? 0
        guard end - count == units - removed else { return false }
        if end != count { return true }
      }
      // A same-length replacement must collapse the original selection.
      guard let selection, let caret = after.selection, caret.length == 0 else { return false }
      return caret.location - selection.location == units
    }
  }

  // A leading newline or tab can be interpreted as Return or Tab by a web
  // editor. Keep separators inside a packet and never split a composed glyph.
  static func packets(_ text: String) -> [[UniChar]]? {
    var result = [[UniChar]]()
    var packet = [UniChar]()
    var index = text.startIndex
    while index != text.endIndex {
      if text[index] == "\n" || text[index] == "\t" { return nil }
      let start = index
      text.formIndex(after: &index)
      while index != text.endIndex && (text[index] == "\n" || text[index] == "\t") {
        text.formIndex(after: &index)
      }
      let units = text[start..<index].utf16
      guard units.count <= 20 else { return nil }
      if packet.count + units.count > 20 {
        result.append(packet)
        packet.removeAll(keepingCapacity: true)
      }
      packet.append(contentsOf: units)
    }
    if !packet.isEmpty { result.append(packet) }
    return result
  }

  static let unconfirmed = "Couldn’t confirm the edit. Check your Mac before sending again."

  static func insert(
    _ text: String, into destination: Focus, allowed: @escaping () -> Bool,
    finish: @escaping (String?) -> Void
  ) {
    let field = destination.field
    let app = destination.app
    guard let current = focus(in: app), current.matches(destination) else { return finish(changed) }
    guard current.editable else { return finish(noField) }
    let before = Position.read(field)
    guard before.count != nil || before.selection != nil else {
      return finish("This field can’t confirm edits. Try another text field.")
    }
    // Only send the next packet after the editor has applied the previous
    // one. WebKit can process back-to-back text events out of order, even
    // though the resulting field has the right total character count.
    let deadline = ProcessInfo.processInfo.systemUptime + 4.5
    let delays = [0.002, 0.005, 0.010, 0.020, 0.040, 0.080, 0.160, 0.300]
    func verify(_ units: Int, then next: @escaping () -> Void, pass: Int = 0) {
      DispatchQueue.main.asyncAfter(deadline: .now() + delays[pass]) {
        guard ProcessInfo.processInfo.systemUptime < deadline, allowed(),
          app.isActive, !IsSecureEventInputEnabled(), !protected(field) else {
          return finish(unconfirmed)
        }
        if before.confirms(Position.read(field), units: units) { return next() }
        guard pass + 1 < delays.count else { return finish(unconfirmed) }
        verify(units, then: next, pass: pass + 1)
      }
    }
    func complete() {
      guard let current = focus(in: app), current.matches(destination) else {
        return finish(unconfirmed)
      }
      finish(nil)
    }
    var writable: DarwinBoolean = false
    if !inWebArea(field),
      AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable)
        == .success, writable.boolValue
    {
      guard let current = focus(in: app), current.matches(destination) else { return finish(changed) }
      let status = AXUIElementSetAttributeValue(
        field, kAXSelectedTextAttribute as CFString, text as CFString)
      if status == .success { return verify(text.utf16.count, then: complete) }
      if status != .attributeUnsupported && status != .notImplemented { return finish(unconfirmed) }
    }
    guard let chunks = packets(text) else {
      return finish("Try shorter text without a leading line break or tab.")
    }
    let source = CGEventSource(stateID: .privateState)
    let pid = app.processIdentifier
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.08)
    func post(_ index: Int, inserted: Int) {
      guard index < chunks.count else { return complete() }
      guard app.isActive, !IsSecureEventInputEnabled(), !protected(field),
        let focused = element(root, kAXFocusedUIElementAttribute)
          ?? element(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute),
        CFEqual(focused, field),
        let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
      else { return finish(unconfirmed) }
      down.flags = []
      up.flags = []
      let chunk = chunks[index]
      chunk.withUnsafeBufferPointer { data in
        down.keyboardSetUnicodeString(stringLength: data.count, unicodeString: data.baseAddress)
      }
      down.postToPid(pid)
      up.postToPid(pid)
      let sent = inserted + chunk.count
      verify(sent, then: { post(index + 1, inserted: sent) })
    }
    post(0, inserted: 0)
  }
}
