import SwiftUI

struct VoiceFingerprint: View {
  let fingerprint: String
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text("Match SHA-256 before installing").font(.callout.weight(.medium))
      Text(fingerprint).font(.system(size: 11, design: .monospaced))
        .textSelection(.enabled).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
  }
}

struct VoiceSetup: View {
  @Environment(\.dismiss) var dismiss
  @ObservedObject var model: AppModel
  @State private var checking = false
  @State private var paired = false

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 9) {
        Image(systemName: "mic.fill").foregroundStyle(.blue)
        Text("Voice with Wispr Flow").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if !model.voiceReady {
        Text("Dictate from your iPhone. Trust this Mac once in iPhone Settings.")
          .fixedSize(horizontal: false, vertical: true)
        if model.voiceStarting {
          ProgressView().controlSize(.small)
        } else {
          if !model.voiceStatus.isEmpty { Text(model.voiceStatus).foregroundStyle(.orange) }
          if model.voiceStatus.contains("expired") {
            Button("Renew Certificate") { model.enableVoice(renew: true) }
          } else {
            Button(model.voiceStatus.isEmpty ? "Enable Voice" : "Try Again") { model.enableVoice() }
              .buttonStyle(.borderedProminent)
          }
        }
      } else if let request = model.request {
        JoinPanel(model: model, request: request).frame(maxWidth: .infinity)
      } else if checking {
        VoiceCheck(model: model, showing: $checking)
      } else {
        HStack(spacing: 20) {
          VStack(spacing: 8) {
            if let image = model.qr {
              Image(nsImage: image).interpolation(.none).resizable().frame(width: 152, height: 152)
                .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 16))
                .accessibilityLabel("Pair with Voice")
            } else {
              Image(systemName: paired ? "checkmark.circle.fill" : "qrcode")
                .font(.system(size: 46)).foregroundStyle(paired ? Color.green : Color.secondary)
              Text(paired ? "Connected" : "Add a device").font(.headline)
              Button("Show QR") {
                paired = false
                model.voicePair()
              }
            }
          }.frame(width: 178)
          VStack(alignment: .leading, spacing: 16) {
            Text(paired ? "Tap the trackpad mic" : "Scan with your iPhone").font(.headline)
            Text("Open Wispr Flow on Mac. Set Push to talk to Fn.")
            if !paired { VoiceFingerprint(fingerprint: model.fingerprint) }
            Text(model.voiceURL).font(.caption.monospaced()).textSelection(.enabled)
              .foregroundStyle(.secondary)
          }.fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Button("Disable Voice", role: .destructive) { model.disableVoice() }
          Spacer()
          Button("Test Wispr Flow") { checking = true }
        }
      }
    }.padding(24).frame(width: 540).fixedSize(horizontal: false, vertical: true)
      .onChange(of: model.phones.count) { before, after in paired = after > before }
  }
}
