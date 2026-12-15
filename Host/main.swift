import Cocoa
import SwiftUI

final class AirDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  var item: NSStatusItem!
  var window: NSWindow!
  var model: AppModel!
  private var termination: DispatchSourceSignal?
  func applicationDidFinishLaunching(_ notification: Notification) {
    do { model = try AppModel() } catch {
      let alert = NSAlert(error: error)
      alert.messageText = "AirControl couldn’t load its local settings."
      alert.runModal()
      NSApp.terminate(nil)
      return
    }
    // Normal process termination should also release Fn and the audio device.
    signal(SIGTERM, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    source.setEventHandler { NSApp.terminate(nil) }
    source.resume()
    termination = source
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.target = self
    item.button?.action = #selector(statusClick)
    item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    model.openWindow = { [weak self] in self?.show() }
    model.didChange = { [weak self] in self?.updateIcon() }
    updateIcon()
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 686, height: 488),
      styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered,
      defer: false)
    window.title = "AirControl"
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.appearance = NSAppearance(named: .darkAqua)
    window.isMovableByWindowBackground = true
    window.isReleasedWhenClosed = false
    window.delegate = self
    window.backgroundColor = NSColor.windowBackgroundColor
    let view = NSHostingView(rootView: AirWindow(model: model))
    view.safeAreaRegions = []
    window.contentView = view
    window.setContentSize(NSSize(width: 686, height: 488))
    window.center()
    model.start()
    show()
  }
  func updateIcon() {
    let name =
      model.signingIn || model.sharingWith != nil
      ? "rectangle.on.rectangle"
      : model.speaking
        ? "mic.fill"
        : model.request != nil
          ? "person.badge.plus" : model.paused ? "pause.circle" : "appletvremote.gen4.fill"
    if item.button?.image?.name() != name {
      item.button?.image =
        NSImage(systemSymbolName: name, accessibilityDescription: "AirControl")
        ?? NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "AirControl")
    }
    item.button?.toolTip =
      model.signingIn ? "AirControl · Apple Screen Sharing is active" : model.sharingWith != nil
      ? "AirControl · Screen View is active"
      : model.paused ? "AirControl paused" : "AirControl · \(model.active.count) connected"
  }
  @objc func statusClick() {
    if NSApp.currentEvent?.type == .rightMouseUp {
      let menu = NSMenu()
      for (title, selector) in [
        ("Open AirControl", #selector(show)),
        ("Away from Home…", #selector(openAway)),
        (model.paused ? "Resume AirControl" : "Pause AirControl", #selector(toggle)),
        ("Quit AirControl", #selector(quit)),
      ] {
        let m = menu.addItem(withTitle: title, action: selector, keyEquivalent: "")
        m.target = self
      }
      item.menu = menu
      item.button?.performClick(nil)
      item.menu = nil
    } else if window.isKeyWindow && window.isVisible {
      window.close()
    } else {
      show()
    }
  }
  @objc func openAway() {
    show()
    model.showAway = true
  }
  @objc func toggle() { model.setPaused(!model.paused) }
  @objc func quit() { NSApp.terminate(nil) }
  @objc func show() {
    model.show()
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }
  func windowWillClose(_ notification: Notification) { model.hide() }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }
  func applicationWillTerminate(_ notification: Notification) { model?.stop() }
}
let app = NSApplication.shared
let delegate = AirDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
