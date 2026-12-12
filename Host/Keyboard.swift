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
  static func focus(in app: NSRunningApplication) -> Focus? {
    guard accepts(app), !IsSecureEventInputEnabled() else { return nil }
    let root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 0.08)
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
    guard message.special == nil, let text = message.text, validText(text) else {
      return "Send a shorter message."
    }
    guard destination.editable else { return noField }
    // Replace only the selection (or insert at the caret). This avoids both
    // the Mac clipboard and interpreting pasted line breaks as Return keys.
    var writable: DarwinBoolean = false
    if AXUIElementIsAttributeSettable(field, kAXSelectedTextAttribute as CFString, &writable)
      == .success && writable.boolValue
    {
      guard stillFocused() else { return changed }
      let status = AXUIElementSetAttributeValue(
        field, kAXSelectedTextAttribute as CFString, text as CFString)
      if status == .success { return nil }
      if status != .attributeUnsupported && status != .notImplemented {
        return "Couldn’t confirm insertion. Check the Mac before sending again."
      }
    }
    // Some browser fields support text input but do not expose an AX setter.
    // Use Unicode text events for these fields, never a synthesized paste shortcut.
    guard !text.contains("\n"), !text.contains("\t") else {
      return "This field accepts one line at a time."
    }
    var packets = [[UniChar]]()
    var buffer = [UniChar]()
    for scalar in text.unicodeScalars {
      let units = String(scalar).utf16
      if buffer.count + units.count > 20 {
        packets.append(buffer)
        buffer = []
      }
      buffer.append(contentsOf: units)
    }
    if !buffer.isEmpty { packets.append(buffer) }
    let source = CGEventSource(stateID: .privateState)
    for packet in packets {
      guard stillFocused(),
        let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
        let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false)
      else {
        return "Typing stopped. Check the text on your Mac."
      }
      down.flags = []
      up.flags = []
      packet.withUnsafeBufferPointer { data in
        down.keyboardSetUnicodeString(stringLength: data.count, unicodeString: data.baseAddress)
      }
      down.postToPid(pid)
      up.postToPid(pid)
    }
    return nil
  }
}
