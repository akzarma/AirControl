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
  @State private var openedInstaller = false

  private var travelSetting: some View {
    VStack(alignment: .leading, spacing: 4) {
      Toggle("Follow Wi-Fi changes automatically", isOn: Binding(
        get: { model.automatic?.followsNetworks == true },
        set: { model.followNetworks($0) }))
      Text("Lancert publishes and keeps a random hostname and each new private IP. This doesn’t change who can connect.")
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
  }

  private var automaticSetup: some View {
    VStack(alignment: .leading, spacing: 10) {
      if model.automaticBusy {
        HStack {
          ProgressView().controlSize(.small)
          Text("Preparing your secure link…")
        }
      } else {
        if !model.automaticStatus.isEmpty {
          Text(model.automaticStatus).foregroundStyle(.orange)
        }
        if model.automatic?.approved != true {
          Text("No iPhone profile needed. The remote stays on Wi-Fi.")
          Text(
            "By enabling, you agree to [Lancert](https://lancert.dev/terms) and [Let’s Encrypt](https://letsencrypt.org/repository/). Lancert publishes and keeps a random name and your local IP (\(model.local?.ip ?? "unavailable")). On this network, address changes register automatically."
          )
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Button(
            model.automatic?.approved == true
              ? "Try Again" : (model.voiceReady ? "Switch to Automatic HTTPS" : "Enable Voice")
          ) {
            model.enableAutomatic()
          }.buttonStyle(.borderedProminent).disabled(!model.lanRunning || model.voiceStarting)
          if !model.voiceReady {
            Button(
              model.voiceStatus.contains("expired")
                ? "Renew Local Certificate" : "Use a Local Certificate…"
            ) {
              model.enableVoice(renew: model.voiceStatus.contains("expired"))
            }.disabled(model.voiceStarting || !model.lanRunning)
          }
        }
      }
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 9) {
        Image(systemName: "mic.fill").foregroundStyle(.blue)
        Text("Voice").font(.title2.bold())
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      if !model.voiceReady {
        if model.voiceStarting {
          ProgressView("Starting Voice…").controlSize(.small)
        } else {
          if model.awayInstallURL != nil {
            Text("Use the private link already on your iPhone.")
            Button("Enable Voice over Tailscale") { model.enablePrivateVoice() }
              .buttonStyle(.borderedProminent)
          } else {
            automaticSetup
          }
          if !model.voiceStatus.isEmpty { Text(model.voiceStatus).foregroundStyle(.orange) }
          if model.automatic?.approved == true {
            Button("Disable Voice", role: .destructive) { model.disableVoice() }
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
            Text(paired ? "Choose a mic on your phone" : "Scan with your iPhone").font(.headline)
            Text("For dictation, open Wispr Flow and set Push to talk to Fn.")
            if model.usingAwayQR || model.automaticHost != nil {
              Label("No iPhone profile needed", systemImage: "checkmark.shield")
                .font(.callout).foregroundStyle(.green)
            } else if !paired {
              VoiceFingerprint(fingerprint: model.fingerprint)
            }
            Text(model.voiceURL).font(.caption.monospaced()).textSelection(.enabled)
              .foregroundStyle(.secondary)
          }.fixedSize(horizontal: false, vertical: true)
        }
        if model.lanRunning && model.automaticHost == nil {
          Divider()
          if model.usingAwayQR {
            DisclosureGroup("Wi-Fi only setup") { automaticSetup }
          } else {
            automaticSetup
          }
        } else if !model.automaticStatus.isEmpty {
          Text(model.automaticStatus).foregroundStyle(.orange)
        }
        if model.automatic?.approved == true { travelSetting }
        if #available(macOS 15.0, *) {
          Divider()
          HStack(alignment: .top, spacing: 14) {
            Image(systemName: "waveform").foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 4) {
              Text("Skydive mic").font(.headline)
              Text(SkydiveAudio.installed
                ? "Enable Skydive mic in Saved Devices for your phone. Open Skydive in ChatGPT and choose Voice."
                : openedInstaller ? "Finish installing on this Mac. If the input doesn’t appear, restart your Mac."
                : "Install the virtual input once. Your usual mic returns when the phone stops streaming.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !SkydiveAudio.installed {
              Button("Install Skydive Mic") {
                guard let package = Bundle.main.url(forResource: "AirControlMic", withExtension: "pkg"),
                  NSWorkspace.shared.open(package) else {
                    model.voiceStatus = "Couldn’t open the microphone installer."
                    return
                }
                openedInstaller = true
              }.disabled(model.speaking)
            } else {
              Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
          }
        }
        HStack {
          Button("Disable Voice", role: .destructive) { model.disableVoice() }
          Spacer()
          Button("Test Wispr Flow") { checking = true }
        }
      }
    }.padding(24).frame(width: 540).fixedSize(horizontal: false, vertical: true)
      .onChange(of: model.automaticHost) { _, _ in paired = false }
      .onChange(of: model.phones.count) { before, after in paired = after > before }
  }
}
