import SwiftUI

struct AwaySetup: View {
  @ObservedObject var model: AppModel
  @ObservedObject var away: Away
  @State private var copied = false
  @State private var signInRequested = false
  private var systemAvailable: Bool {
    NSWorkspace.shared.runningApplications.contains {
      ["io.tailscale.ipn.macos", "io.tailscale.ipn.macsys"].contains($0.bundleIdentifier ?? "")
    }
  }
  private func signIn() {
    signInRequested = true
    model.chooseAway(.embedded)
  }
  private func copy(_ link: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(link, forType: .string)
    copied = true
  }

  var body: some View {
    VStack(spacing: 16) {
      if let request = model.request {
        JoinPanel(model: model, request: request)
      } else {
        Image(systemName: away.host == nil ? "globe" : "checkmark.shield.fill")
          .font(.system(size: 36, weight: .medium))
          .foregroundStyle(away.host == nil ? Color.accentColor : .green)
        Text(away.host == nil ? "Away from Home" : "This Mac is ready")
          .font(.title2.bold())
        if !model.running {
          Text("Resume AirControl on your home network first.")
        } else if let link = away.address {
          Text("Use this link on your Home Screen. It stays the same when Wi-Fi changes.")
          if let qr = AppModel.qrCode(link + "?setup=away#mac." + model.session.advertisedKey) {
            Image(nsImage: qr).interpolation(.none).resizable().frame(width: 134, height: 134)
              .padding(10).background(.white, in: RoundedRectangle(cornerRadius: 16))
              .accessibilityLabel("Scan for the private remote")
          }
          Button(copied ? "Copied" : "Copy Home Screen Link") { copy(link + "?setup=away") }.capsuleButton()
          Text("Connect Tailscale on your iPhone before scanning. Keep this Mac awake.")
            .font(.callout).foregroundStyle(.secondary)
        } else if away.mode == .off {
          Text("Reach this Mac over cellular or another Wi-Fi network. Only your own Tailscale devices can connect.")
          if systemAvailable {
            Button("Use Tailscale on this Mac") { model.chooseAway(.system) }
              .buttonStyle(.borderedProminent).controlSize(.large)
            Button("Sign in with built-in Tailscale", action: signIn).buttonStyle(.link)
          } else {
            Button("Sign in to Tailscale", action: signIn)
              .buttonStyle(.borderedProminent).controlSize(.large)
            Button("Use an existing Mac connection") { model.chooseAway(.system) }.buttonStyle(.link)
          }
          Text("Use the same account in Tailscale on iPhone. The HTTPS certificate lists the device name in public certificate logs.")
            .font(.callout).foregroundStyle(.secondary)
        } else {
          Text(away.message)
          if let login = away.login {
            Button("Continue in Browser") { NSWorkspace.shared.open(login) }
              .buttonStyle(.borderedProminent)
          } else if away.failed {
            Button("Try Again") { model.chooseAway(away.mode) }.capsuleButton()
            if away.mode == .system {
              Button("Sign in with built-in Tailscale", action: signIn).buttonStyle(.link)
            }
            if away.message.contains("HTTPS") {
              Link("Open Tailscale DNS", destination: URL(string: "https://login.tailscale.com/admin/dns")!)
            }
          } else {
            ProgressView().controlSize(.small)
          }
        }
      }
      HStack {
        if away.mode != .off {
          Button("Turn Off Away", role: .destructive) { model.chooseAway(.off) }.capsuleButton()
        }
        Spacer()
        Button("Done") { model.showAway = false }.keyboardShortcut(.defaultAction)
      }
    }
    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    .padding(26).frame(width: 368).preferredColorScheme(.dark)
    .onChange(of: away.login) { _, login in
      if signInRequested, let login {
        signInRequested = false
        NSWorkspace.shared.open(login)
      }
    }
  }
}
