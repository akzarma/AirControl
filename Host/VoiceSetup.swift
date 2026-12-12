import SwiftUI

struct VoiceSetup: View {
  @Environment(\.dismiss) var dismiss
  @ObservedObject var model: AppModel
  @State private var pairing = false
  @State private var checking = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Image(systemName: "mic.fill").foregroundStyle(.blue)
        Text("Voice with Wispr Flow").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if !model.voiceReady {
        Text(
          "Use your iPhone as a wireless mic for Wispr Flow on this Mac. AirControl creates a virtual input and a local HTTPS address. AirControl switches Flow’s input during dictation and switches it back afterward. The Mac default stays the same."
        )
        Text(
          "You’ll need to install and trust a certificate on your iPhone once. Only trust the certificate from this Mac after checking its fingerprint."
        )
        if model.voiceStarting {
          ProgressView().controlSize(.small)
        } else {
          if !model.voiceStatus.isEmpty { Text(model.voiceStatus).foregroundStyle(.orange) }
          Button(model.voiceStatus.isEmpty ? "Enable Voice" : "Try Again") { model.enableVoice() }
            .buttonStyle(.borderedProminent)
          if model.voiceStatus.contains("expired") {
            Button("Renew Voice Certificate") { model.enableVoice(renew: true) }
          }
        }
      } else if checking {
        VoiceCheck(model: model, showing: $checking)
      } else {
        HStack(spacing: 20) {
          VStack(spacing: 8) {
            if let image = pairing ? model.secureQR : model.certQR {
              Image(nsImage: image).interpolation(.none).resizable().frame(width: 146, height: 146)
                .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 16))
            }
            if pairing {
              if model.secureQR != nil, let code = model.code {
                Text(code).font(.title3.monospacedDigit().bold())
              }
              Button("New Code") { model.voicePair() }
            } else {
              Text("Public certificate").font(.callout).foregroundStyle(.secondary)
            }
          }.frame(width: 170)
          VStack(alignment: .leading, spacing: 10) {
            if pairing {
              Text("2. Connect to Voice").font(.headline)
              Text(
                "Scan this code to pair the secure remote in Safari. Add this address to your Home Screen for mic access."
              )
              Text(model.voiceURL).textSelection(.enabled).font(.callout.monospaced())
                .foregroundStyle(.secondary)
              Text(
                "Open Wispr Flow with Push to talk set to Fn. AirControl temporarily selects its virtual input in Flow, then restores the previous mic."
              )
              Text(
                "Click a text field on your Mac, then tap the remote’s mic. Finish speaking before tapping Stop."
              ).foregroundStyle(.secondary)
            } else {
              Text("1. Trust this Mac on your iPhone").font(.headline)
              Text(
                "Scan in Safari. In Settings, open Profile Downloaded. Check the SHA-256 fingerprint in More Details before installing."
              )
              Text(model.fingerprint).font(.system(size: 11, design: .monospaced)).textSelection(
                .enabled
              ).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
              Text(
                "Under General → About → Certificate Trust Settings, enable only the matching AirControl Voice certificate."
              )
            }
          }.font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Button("Disable Voice", role: .destructive) {
            model.disableVoice()
            pairing = false
          }
          Button("Test Wispr Flow") { checking = true }
          Spacer()
          Button(pairing ? "Show Certificate" : "Pair Secure Remote") {
            pairing.toggle()
            if pairing { model.voicePair() }
          }.buttonStyle(.borderedProminent)
        }
      }
    }.padding(24).frame(width: 590).fixedSize(horizontal: false, vertical: true)
  }
}
