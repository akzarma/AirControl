import CoreGraphics
import Darwin
import Foundation

// DisplayServices is an optional macOS framework with no stable public ABI.
// Read and write only a currently active panel for which macOS reports support.
// Unsupported monitors retain their own physical or TV controls.
struct Brightness {
  typealias CanChange = @convention(c) (CGDirectDisplayID) -> Bool
  typealias Read = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
  typealias Write = @convention(c) (CGDirectDisplayID, Float) -> Int32
  private struct Driver {
    let supports: CanChange
    let get: Read
    let set: Write
    init?() {
      guard
        let framework = dlopen(
          "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
          RTLD_LAZY | RTLD_LOCAL)
      else { return nil }
      guard let can = dlsym(framework, "DisplayServicesCanChangeBrightness"),
        let read = dlsym(framework, "DisplayServicesGetBrightness"),
        let write = dlsym(framework, "DisplayServicesSetBrightness")
      else {
        dlclose(framework)
        return nil
      }
      supports = unsafeBitCast(can, to: CanChange.self)
      get = unsafeBitCast(read, to: Read.self)
      set = unsafeBitCast(write, to: Write.self)
    }
  }
  private static let driver = Driver()
  let display: CGDirectDisplayID
  let value: Float
  var percent: Int { Int((value * 100).rounded()) }
  var label: String { CGDisplayIsBuiltin(display) != 0 ? "Built-in display" : "Main display" }
  init?() {
    guard let driver = Self.driver else { return nil }
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(32, &ids, &count) == .success else { return nil }
    let active = ids.prefix(Int(count))
    // Prefer the MacBook panel during a movie, even if the TV is the main display.
    let choices = active.filter { CGDisplayIsBuiltin($0) != 0 } + [CGMainDisplayID()]
    for id in choices where active.contains(id) && CGDisplayIsAsleep(id) == 0 && driver.supports(id)
    {
      var measured: Float = 0
      if driver.get(id, &measured) == 0, measured.isFinite, (0...1).contains(measured) {
        display = id
        value = measured
        return
      }
    }
    return nil
  }
  func set(percent: Int) -> Bool {
    guard let driver = Self.driver, (1...100).contains(percent), CGDisplayIsActive(display) != 0,
      CGDisplayIsAsleep(display) == 0, driver.supports(display)
    else { return false }
    return driver.set(display, Float(percent) / 100) == 0
  }
}
