import CoreAudio
import Foundation

// Resolve exactly the disposable test UID across process boundaries.
// Report level and arrival only. No default input or captured recording.
@main struct Receiver {
  static func main() {
    let argument = CommandLine.arguments[1]
    precondition(argument.hasPrefix("app.aircontrol.test."))
    var device: AudioObjectID = 0
    var addr = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
      mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
    let uid = argument as CFString
    var size: UInt32 = 4
    let status = withUnsafePointer(to: uid) { ptr in
      AudioObjectGetPropertyData(1, &addr, 8, ptr, &size, &device)
    }
    precondition(status == 0 && device != 0)
    let q = DispatchQueue(label: "test.audio")
    var proc: AudioDeviceIOProcID?
    var peak: Float = 0
    var arrivals = [Double]()
    arrivals.reserveCapacity(20)
    var lastLoud = 0.0
    let attach = AudioDeviceCreateIOProcIDWithBlock(&proc, device, q) { _, input, _, _, _ in
      let samples = input.pointee.mBuffers
      guard let floats = samples.mData?.assumingMemoryBound(to: Float.self) else { return }
      var level: Float = 0
      for i in 0..<Int(samples.mDataByteSize / 4) { level = max(level, abs(floats[i])) }
      peak = max(peak, level)
      if level > 0.01 {
        let now = Date().timeIntervalSince1970 * 1000
        if now - lastLoud > 114 { arrivals.append(now) }
        lastLoud = now
      }
    }
    guard attach == 0, let proc else { exit(1) }
    defer { AudioDeviceDestroyIOProcID(device, proc) }
    guard AudioDeviceStart(device, proc) == 0 else { exit(1) }
    defer { AudioDeviceStop(device, proc) }
    // Exercise the same live process-to-input check as SkydiveInput using
    // only this disposable receiver. Do not inspect other apps' audio.
    var recognized = false
    for _ in 0..<25 {
      if let reader = try? AudioHardwareSystem.shared.process(for: getpid()),
        (try? reader.isRunningInput) == true,
        hasInputReader(device) {
        recognized = true
        break
      }
      usleep(40_000)
    }
    guard recognized else { print("Could not verify the process and input device"); exit(1) }
    print("Receiver ready")
    fflush(stdout)
    let deadline = Date().addingTimeInterval(35)
    while Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.03))
      if q.sync(execute: { arrivals.count >= 20 }) { break }
    }
    q.sync {
      print(peak, arrivals.map { String($0) }.joined(separator: " "))
      fflush(stdout)
    }
    RunLoop.main.run(until: Date().addingTimeInterval(3))
  }
}
