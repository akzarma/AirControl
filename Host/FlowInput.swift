import Cocoa

// Use only the checkmarked items in Flow's Dictation > Microphone menu.
// The menu is rebuilt after a choice, so never retain an AX element across calls.
struct FlowInput {
  struct Choice {
    let name: String
    let checked: Bool
    let enabled: Bool
    let choose: () -> Bool
    var virtual: Bool {
      name == "AirControl Mic (Virtual)" || name == "AirControl Mic (Virtual) (Aggregate)"
    }
    var identity: String {
      // The physical device in parentheses can change while Auto-detect is selected.
      name.hasPrefix("Auto-detect (") ? "Auto-detect" : name
    }
  }
  enum State: Equatable { case ready, switching, unavailable }

  private(set) var prior: String?
  private var switched = false
  var read: () -> [Choice]
  init(read: @escaping () -> [Choice] = FlowInput.options) { self.read = read }

  private func unique(_ rows: [Choice], matching test: (Choice) -> Bool) -> Choice? {
    let matches = rows.filter(test)
    return matches.count == 1 ? matches.first : nil
  }
  mutating func begin() -> State {
    let rows = read()
    guard let selected = unique(rows, matching: { $0.checked }),
      let input = unique(rows, matching: { $0.virtual }), input.enabled
    else { return .unavailable }
    if selected.virtual { return .ready }
    guard selected.enabled, unique(rows, matching: { $0.identity == selected.identity }) != nil
    else {
      return .unavailable
    }
    prior = selected.identity
    switched = false
    if !input.choose() {
      prior = nil
      return .unavailable
    }
    return .switching
  }
  mutating func ready() -> Bool {
    guard let current = unique(read(), matching: { $0.checked }), current.virtual else {
      return false
    }
    switched = true
    return true
  }
  // Return false while a menu update is outstanding. A different user
  // selection takes precedence, including during a delayed restore.
  mutating func restore() -> Bool {
    guard let prior else { return true }
    let rows = read()
    guard let current = unique(rows, matching: { $0.checked }) else { return false }
    if !current.virtual {
      if !switched && current.identity == prior { return false }
      self.prior = nil
      return true
    }
    guard let old = unique(rows, matching: { $0.identity == prior }), old.enabled else {
      return false
    }
    guard old.choose() else { return false }
    // An AX press can succeed before Electron redraws the menu. Confirm
    // its checkmark on the next read, with bounded retries in the adapter.
    switched = true
    guard let updated = unique(read(), matching: { $0.checked }), !updated.virtual else {
      return false
    }
    self.prior = nil
    return true
  }

  static func options() -> [Choice] {
    guard
      let flow = NSRunningApplication.runningApplications(
        withBundleIdentifier: "com.electron.wispr-flow"
      ).first
    else { return [] }
    let app = AXUIElementCreateApplication(flow.processIdentifier)
    AXUIElementSetMessagingTimeout(app, 0.12)
    func attr(_ el: AXUIElement, _ key: String) -> CFTypeRef? {
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(el, key as CFString, &value) == .success else {
        return nil
      }
      return value
    }
    func children(_ el: AXUIElement) -> [AXUIElement] {
      attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    func title(_ el: AXUIElement) -> String { attr(el, kAXTitleAttribute) as? String ?? "" }
    func submenu(_ el: AXUIElement) -> AXUIElement? {
      children(el).first { attr($0, kAXRoleAttribute) as? String == kAXMenuRole }
    }
    guard let raw = attr(app, kAXMenuBarAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID(),
      let item = children(raw as! AXUIElement).first(where: { title($0) == "Dictation" }),
      let dictation = submenu(item),
      let microphones = children(dictation).first(where: {
        submenu($0) != nil && title($0) == "Microphone"
      }),
      let menu = submenu(microphones)
    else { return [] }
    return children(menu).compactMap { element in
      let name = title(element)
      guard !name.isEmpty else { return nil }
      let mark = attr(element, kAXMenuItemMarkCharAttribute) as? String ?? ""
      return Choice(
        name: name, checked: !mark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        enabled: attr(element, kAXEnabledAttribute) as? Bool == true,
        choose: { AXUIElementPerformAction(element, kAXPressAction as CFString) == .success })
    }
  }
}
