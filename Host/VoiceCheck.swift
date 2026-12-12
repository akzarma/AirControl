import AVFAudio
import SwiftUI

// Let a user check the actual dictation provider without pairing a phone.
// The only source here is a fixed local speech synthesizer sample.
enum VoiceSample {
  static func generate() throws -> Data {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("sample.wav")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    process.arguments = [
      "--file-format=WAVE", "--data-format=LEI16@24000", "-o", url.path, "AirControl voice test.",
    ]
    process.standardError = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
    let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: false)
    guard file.processingFormat.sampleRate == 24000, file.processingFormat.channelCount == 1,
      (1...240000).contains(file.length),
      let buffer = AVAudioPCMBuffer(
        pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
    else { throw CocoaError(.fileReadCorruptFile) }
    try file.read(into: buffer)
    guard let channel = buffer.int16ChannelData?[0], buffer.frameLength > 0 else {
      throw CocoaError(.fileReadCorruptFile)
    }
    var data = Data(count: VoicePCM.byteCount * 16)
    data.append(Data(bytes: channel, count: Int(buffer.frameLength) * 2))
    data.append(Data(count: VoicePCM.byteCount * 24 - data.count % VoicePCM.byteCount))
    return data
  }
}

struct VoiceCheck: View {
  @ObservedObject var model: AppModel
  @Binding var showing: Bool
  @State private var sample = ""
  @State private var status = ""
  @State private var task: Task<Void, Never>?
  @FocusState private var focused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Test Wispr Flow").font(.headline)
      Text(
        "Open Wispr Flow and set Push to talk to Fn. AirControl uses Flow’s microphone menu for the test and restores the previous input."
      )
      Text(
        "AirControl sends a generated “AirControl voice test” to Flow. Flow can process and save this like any dictation. A different input could pick up sound in the room."
      ).foregroundStyle(.secondary)
      TextField("The test phrase should appear here", text: $sample)
        .textFieldStyle(.roundedBorder).focused($focused)
      if !status.isEmpty { Text(status).fixedSize(horizontal: false, vertical: true) }
      HStack {
        Button("Back") { showing = false }.disabled(task != nil)
        Spacer()
        if let task {
          ProgressView().controlSize(.small)
          Button("Stop Test") { task.cancel() }
        } else {
          Button("Run Test") { run() }.buttonStyle(.borderedProminent).disabled(model.speaking)
        }
      }
    }.onDisappear { task?.cancel() }
  }

  private func run() {
    guard task == nil, !model.speaking else { return }
    guard model.permission else {
      status = "Allow AirControl in Accessibility first."
      return
    }
    sample = ""
    NSApp.activate(ignoringOtherApps: true)
    if let window = NSApp.windows.first(where: { $0.isSheet && $0.isVisible }) {
      window.makeKeyAndOrderFront(nil)
    }
    focused = true
    status = "Preparing sample…"
    task = Task { @MainActor in
      defer { task = nil }
      do {
        let audio = try await Task.detached(priority: .userInitiated) { try VoiceSample.generate() }
          .value
        try Task.checkCancellation()
        focused = true
        try await Task.sleep(nanoseconds: 100_000_000)
        status = "Sending sample to Wispr Flow…"
        if let issue = try await model.testVoice(audio, validate: { focused && NSApp.isActive }) {
          status = issue
          return
        }
        status = "Waiting for Flow to insert the phrase…"
        for _ in 0..<100 {
          try await Task.sleep(nanoseconds: 100_000_000)
          if !sample.isEmpty {
            status = "Text received. Check the phrase above."
            return
          }
          if !focused || !NSApp.isActive { break }
        }
        status = "No text received here. Check Flow’s microphone, Fn shortcut and permissions."
      } catch is CancellationError {
        status = "Test stopped."
      } catch {
        status = "Couldn’t prepare sample speech on this Mac."
      }
    }
  }
}
