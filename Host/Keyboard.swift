import ApplicationServices
import Carbon.HIToolbox
import Cocoa

// These are the only discrete keys exposed by the text composer. No modifier
// combinations or arbitrary key codes are accepted from the network.
enum KeyboardInput {
  static let keys: [String: CGKeyCode] = [
    "escape": 53, "tab": 48, "return": 36, "backspace": 51, "delete": 117, "space": 49,
    "left": 123, "right": 124, "up": 126, "down": 125, "home": 115, "end": 119,
  ]
  static let editors: Set<String> = [
    "com.apple.TextEdit", "com.apple.Notes", "com.apple.iWork.Pages", "com.apple.iWork.Keynote",
    "com.apple.iWork.Numbers", "com.apple.MobileSMS", "com.apple.mail", "com.apple.reminders",
    "com.apple.Spotlight", "com.apple.finder", "com.microsoft.Word", "com.apple.Maps",
    "com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.apple.podcasts", "com.apple.AppStore",
  ]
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
  static func editable(_ field: AXUIElement) -> Bool {
    guard let role = attribute(field, kAXRoleAttribute) as? String,
      ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role),
      attribute(field, kAXEnabledAttribute) as? Bool != false,
      attribute(field, kAXSubroleAttribute) as? String != "AXSecureTextField",
      attribute(field, "AXProtectedContent") as? Bool != true
    else { return false }
    return true
  }

  // Collect only process and focus metadata. Never inspect existing text.
  static func send(_ message: Message, to app: NSRunningApplication) -> String? {
    let noField = "Click a regular text field on your Mac first."
    let changed = "The active Mac window changed. Reopen the keyboard."
    let blocked = "Unavailable in secure fields or dialogs."
    guard !IsSecureEventInputEnabled() else { return blocked }
    let pid = app.processIdentifier
    let root = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root, 0.15)
    guard let window = element(root, kAXFocusedWindowAttribute),
      attribute(window, kAXModalAttribute) as? Bool != true,
      !["AXDialog", "AXSystemDialog"].contains(
        attribute(window, kAXSubroleAttribute) as? String ?? ""),
      (attribute(window, "AXSheets") as? [Any])?.isEmpty != false,
      let field = element(root, kAXFocusedUIElementAttribute)
    else { return noField }
    if attribute(field, kAXSubroleAttribute) as? String == "AXSecureTextField"
      || attribute(field, "AXProtectedContent") as? Bool == true
    {
      return blocked
    }
    func stillFocused() -> Bool {
      guard app.isActive, !IsSecureEventInputEnabled(),
        let focused = element(root, kAXFocusedUIElementAttribute)
      else { return false }
      return CFEqual(focused, field)
    }
    guard stillFocused() else { return changed }
    if let special = message.special, message.text == nil, let code = keys[special] {
      guard
        editable(field)
          || ["escape", "tab", "left", "right", "up", "down", "home", "end"].contains(special)
      else { return noField }
      guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
        let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
      else { return "Key unavailable." }
      down.flags = []
      up.flags = []
      down.postToPid(pid)
      up.postToPid(pid)
      return nil
    }
    guard message.special == nil, let text = message.text, validText(text) else {
      return "Send a shorter message."
    }
    guard editable(field) else { return noField }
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
