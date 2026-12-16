import AppKit
import SwiftUI

extension View {
  fileprivate func insetPanel(radius: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return background(.white.opacity(0.065), in: shape)
      .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.7))
  }
  @ViewBuilder func capsuleButton() -> some View {
    if #available(macOS 26.0, *) {
      self.buttonStyle(.glass).buttonBorderShape(.capsule).foregroundStyle(.white)
    } else {
      self.buttonStyle(.bordered).buttonBorderShape(.capsule)
    }
  }
}
struct AirWindow: View {
  @ObservedObject var model: AppModel
  @State private var removing: Peer?
  @State private var help = false
  @State private var voiceSetup = false
  @State private var confirmDisconnect = false
  @State private var editing: Peer?
  @State private var alias = ""
  @State private var pointer = false
  private var connecting: Bool { model.picture || model.phones.isEmpty }
  var body: some View {
    ZStack {
      Color(nsColor: .windowBackgroundColor)
      VStack(spacing: 0) {
        HStack(spacing: 22) {
          leading.frame(maxWidth: .infinity, alignment: .leading)
          Group {
            if !model.running {
              networkState
            } else if let request = model.request {
              JoinPanel(model: model, request: request)
            } else if connecting {
              pairingPanel
            } else {
              devices
            }
          }
          .frame(width: 262, height: 326)
          .padding(12).insetPanel(radius: 30)
        }
        .frame(height: 350)
        Spacer()
        footer
      }.padding(.horizontal, 30).padding(.bottom, 22).padding(.top, 49)
    }
    .frame(width: 686, height: 488).ignoresSafeArea()
    .foregroundStyle(.white).preferredColorScheme(.dark)
    .alert(
      "Remove \(removing?.displayName ?? "device")?",
      isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
      presenting: removing
    ) { phone in
      Button("Cancel", role: .cancel) {}
      Button("Remove", role: .destructive) { model.forget(phone) }
    } message: { _ in
      Text(
        "This disconnects the device and its Home Screen app. Turn off automatic connections to require approval if it rejoins."
      )
    }
    .alert("Disconnect Apple Screen Sharing?", isPresented: $confirmDisconnect) {
      Button("Keep Connected", role: .cancel) {}
      Button("Disconnect", role: .destructive) { model.session.stopSignIn() }
    } message: {
      Text("Disconnecting can lock this Mac again.")
    }
    .onChange(of: model.signingIn) { _, active in
      if !active { confirmDisconnect = false }
    }
    .alert("Allow Screen Recording", isPresented: $model.needsScreenAccess) {
      Button("Open Settings") {
        if let url = URL(
          string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        {
          NSWorkspace.shared.open(url)
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "Allow AirControl under Privacy & Security → Screen & System Audio Recording. Reopen AirControl if asked, then retry Screen View."
      )
    }
    .alert("Couldn’t save changes", isPresented: $model.failure) { Button("OK") {} }
    .sheet(item: $editing) { phone in
      VStack(alignment: .leading, spacing: 16) {
        Text("Edit Device").font(.title2.bold())
        TextField(phone.name, text: $alias).textFieldStyle(.roundedBorder)
          .font(.body).controlSize(.large).accessibilityLabel("Device name")
        Toggle("Mouse and keyboard", isOn: $pointer).toggleStyle(.switch)
        Text("Allow this device to move the pointer and send text and special keys to this Mac.")
          .foregroundStyle(.secondary)
        HStack {
          Button("Remove…", role: .destructive) {
            editing = nil
            DispatchQueue.main.async { removing = phone }
          }
          Spacer()
          Button("Cancel") { editing = nil }.keyboardShortcut(.cancelAction)
          Button("Save") {
            model.edit(phone, alias: alias, pointer: pointer)
            editing = nil
          }.keyboardShortcut(.defaultAction)
        }
      }.frame(width: 340).padding(24)
    }
    .sheet(isPresented: $model.showAway) {
      AwaySetup(model: model, away: model.away)
    }
    .sheet(isPresented: $voiceSetup) {
      VoiceSetup(model: model)
        .onAppear { model.voiceSetup(true) }
        .onDisappear { model.voiceSetup(false) }
    }
    .sheet(isPresented: $help) {
      VStack(alignment: .leading, spacing: 17) {
        Text("Connecting to this Mac").font(.title2.bold())
        if !model.permission {
          Text(
            "For mouse and playback, check AirControl under Privacy & Security → \(Controls.accessPane). If the switch is already on after an update, remove the old entry and add the running app again."
          )
          Button("Show This Copy in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
          }
        }
        Text(
          "Keep AirControl running. Start on your home Wi-Fi or Ethernet. To connect over cellular, choose Away in AirControl."
        )
        Text(
          "Tap this Mac in Nearby Macs. Turn off automatic connections to review new requests here. Scanning your QR also connects directly."
        )
        Text(
          "Choose Share → Add to Home Screen in Safari. Saved devices reconnect automatically. Tap the Mac name on your phone to see nearby AirControl Macs."
        )
        Text(
          "Use only trusted networks. The controls use encrypted messages, but Safari loads the app itself over local HTTP."
        )
        .foregroundStyle(.white.opacity(0.65))
        HStack {
          Spacer()
          Button("Done") { help = false }.keyboardShortcut(.defaultAction)
        }
      }.frame(width: 360).padding(24).preferredColorScheme(.dark)
    }
  }
  var leading: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Site/icon-180.png"),
          let image = NSImage(contentsOf: url)
        {
          Image(nsImage: image).resizable().frame(width: 31, height: 31).clipShape(
            .rect(cornerRadius: 7))
        }
        Text("AirControl").font(.system(size: 19, weight: .semibold))
      }
      Spacer()
      Text(
        !model.running
          ? (model.paused ? "Remote paused" : "Local network")
          : model.request != nil
            ? "Connect a device?"
            : (connecting
              ? "Connect your iPhone" : (model.active.isEmpty ? "Your devices" : "Connected"))
      )
      .font(.system(size: 32, weight: .bold)).tracking(-0.8).lineLimit(1).minimumScaleFactor(0.8)
      Text(
        !model.running
          ? "Your Mac and iPhone connect directly over your home network."
          : model.request != nil
            ? "Only allow a request you started. Check that the address matches your phone."
            : (connecting
              ? (model.directOnly
                ? "Open AirControl Nearby on your iPhone. Leave Wi-Fi and Bluetooth on."
                : model.usingAwayQR
                ? "Connect Tailscale on your iPhone. Scan the code and add AirControl to your Home Screen."
                : model.waitingForAwayQR
                  ? "Waiting for your private address. Your saved Home Screen app will reconnect automatically."
                  : "Scan on the same Wi-Fi. For one link across networks, choose Away.")
              : model.session.displayName)
      )
      .font(.system(size: 15)).lineSpacing(2)
      .foregroundStyle(.white.opacity(0.74)).fixedSize(horizontal: false, vertical: true)
      .padding(.top, 8).frame(maxWidth: 300, alignment: .leading)
      Spacer()
      if model.running && connecting && model.usingAwayQR && model.request == nil,
        let link = model.awayInstallURL
      {
        Label("Same link even if Wi-Fi changes", systemImage: "checkmark.shield")
          .font(.callout).foregroundStyle(.green)
        Text(link).font(.caption.monospaced()).textSelection(.enabled)
          .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if model.running && connecting && model.waitingForAwayQR && !model.directOnly && model.request == nil {
        Button("Check Tailscale") { model.showAway = true }.capsuleButton()
      } else if model.lanRunning && connecting && model.lanVoiceReady && model.qr != nil && model.request == nil
      {
        if model.automaticHost != nil {
          Label("Voice ready · No iPhone profile needed", systemImage: "checkmark.shield")
            .font(.callout).foregroundStyle(.green)
          Text(model.voiceURL).font(.caption.monospaced()).textSelection(.enabled)
            .foregroundStyle(.secondary)
        } else {
          VoiceFingerprint(fingerprint: model.fingerprint)
        }
      } else if model.lanRunning && connecting && model.request == nil {
        VStack(alignment: .leading, spacing: 4) {
          Text("Or enter this address in Safari").font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.65))
          HStack(spacing: 8) {
            Text(model.address).font(.system(size: 16, weight: .semibold)).monospacedDigit()
              .textSelection(.enabled)
            Button {
              model.copyAddress()
            } label: {
              Image(systemName: model.copied ? "checkmark" : "doc.on.doc").frame(
                width: 19, height: 19)
            }
            .capsuleButton().help("Copy local address")
          }
        }
      } else if model.running && model.request != nil {
        EmptyView()
      } else if model.running {
        Button {
          model.newInvite()
        } label: {
          Label("Add Device", systemImage: "qrcode").foregroundStyle(.white).padding(
            .horizontal, 5
          ).frame(height: 29)
        }
        .capsuleButton()
      } else {
        Button {
          if model.paused { model.setPaused(false) } else { model.network(force: true) }
        } label: {
          Text(model.paused ? "Resume AirControl" : "Try Again").frame(height: 29).padding(
            .horizontal, 6)
        }.capsuleButton()
      }
      Spacer()
      VStack(alignment: .leading, spacing: 3) {
        Toggle(
          "Auto-connect nearby devices",
          isOn: Binding(
            get: { model.automaticNearby }, set: { model.setAutomaticNearby($0) }
          )
        ).toggleStyle(.checkbox).font(.system(size: 13, weight: .medium))
        Text(
          model.automaticNearby
            ? "Anyone on this network can view and control this Mac."
            : "Approve new nearby devices on this Mac."
        )
        .font(.caption).foregroundStyle(.white.opacity(0.7))
        .fixedSize(horizontal: false, vertical: true)
      }.padding(.bottom, 12)
      HStack(spacing: 11) {
        Image(systemName: model.permission ? "checkmark.circle.fill" : "hand.raised.fill")
          .foregroundStyle(
            model.permission
              ? Color.green : Color.orange
          ).font(.system(size: 18))
        VStack(alignment: .leading, spacing: 3) {
          Text("Mac controls").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
          Text(model.permission ? "Mouse, typing and playback enabled" : Controls.accessPane)
            .lineLimit(2)
            .font(
              .caption
            ).foregroundStyle(.white.opacity(0.65))
        }
        Spacer()
        if !model.permission {
          Button("Enable") { Controls.askPermission() }.capsuleButton().help(
            "Open \(Controls.accessPane) for AirControl")
        }
      }.padding(14).insetPanel(radius: 20)
    }.frame(height: 337)
  }
  var footer: some View {
    HStack(spacing: 9) {
      Circle().fill(model.running ? Color.green : Color.orange).frame(width: 8, height: 8)
      Text(
        model.running
          ? (model.lanRunning ? "Local network" : model.directOnly ? "Nearby" : "Tailscale")
          : (model.paused ? "Paused" : "Offline")
      )
      .fontWeight(.medium)
      if model.awake > 0 {
        Button("End timer · \((model.awake+59)/60)m") { model.endTimer() }.capsuleButton()
      }
      Spacer()
      if model.picture && !model.phones.isEmpty {
        Button("Devices") { model.devices() }.capsuleButton()
      }
      if model.signingIn {
        Button { confirmDisconnect = true } label: {
          Label("Apple Screen Sharing", systemImage: "rectangle.on.rectangle").labelStyle(.iconOnly)
        }.capsuleButton().foregroundStyle(.orange)
          .help("Apple Screen Sharing is active. Manage connection…")
      }
      if model.sharingWith != nil {
        Button("Revoke Screen View") { model.stopSharing() }
          .capsuleButton().foregroundStyle(.red).help(
            "Remove screen access for this device. This can disconnect Apple Screen Sharing and lock your Mac.")
      }
      if model.speaking {
        Button("Stop voice") { model.stopSpeaking() }.capsuleButton().foregroundStyle(.red)
      } else if model.running {
        Button {
          voiceSetup = true
        } label: {
          Label(model.voiceReady ? "Voice" : "Set Up Voice", systemImage: "mic.fill")
        }.capsuleButton().help("Voice Setup")
      }
      if !model.paused {
        Button { model.showAway = true } label: {
          if model.awake > 0 || model.sharingWith != nil || model.signingIn {
            Image(systemName: "globe")
          } else {
            Label("Away", systemImage: "globe")
          }
        }.capsuleButton().help("Away from Home · Tailscale").accessibilityLabel("Away from Home")
      }
      Button {
        help = true
      } label: {
        Image(systemName: "questionmark").frame(width: 16, height: 18)
      }.capsuleButton().help("Connection help")
      Menu {
        Button(model.paused ? "Resume AirControl" : "Pause AirControl") {
          model.setPaused(!model.paused)
        }
        if !model.paused {
          if model.signingIn {
            Button("Disconnect Apple Screen Sharing…") { confirmDisconnect = true }
          }
          Toggle("Nearby over peer-to-peer Wi-Fi", isOn: $model.nearbyEnabled)
          Button("Away from Home…") { model.showAway = true }
          if model.phones.contains(where: { $0.canViewScreen && !$0.canUnlock }) {
            Button("Enable Unlock Mac for Saved Devices…") { model.requestSignIn(model.phones) }
          }
          if let link = model.awayInstallURL {
            Button("Copy Home Screen Link") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(link + "?setup=away", forType: .string)
            }
          }
        }
        if model.lanRunning {
          Button("Copy Bonjour Address") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(model.accessURL, forType: .string)
          }
        }
        Divider()
        Button("Quit AirControl") { NSApp.terminate(nil) }.keyboardShortcut("q")
      } label: {
        Image(systemName: "ellipsis").frame(width: 22, height: 20)
      }
      .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 9)
      .padding(.vertical, 5).insetPanel(radius: 16)
      .help("Options")
    }.font(.system(size: 13)).frame(height: 34)
  }
  @ViewBuilder var pairingPanel: some View {
    if let image = model.qr {
      VStack(spacing: 14) {
        Image(nsImage: image).interpolation(.none).resizable()
          .frame(width: 194, height: 194).padding(18)
          .background(.white, in: RoundedRectangle(cornerRadius: 22))
          .accessibilityLabel("Scan to connect with AirControl")
        if model.away.mode != .off && model.lanRunning {
          Picker("Connection", selection: $model.preferAwayQR) {
            Text("Tailscale").tag(true)
            Text("Wi-Fi only").tag(false)
          }.labelsHidden().pickerStyle(.segmented).frame(width: 230)
        } else {
          Label("Scan with Camera", systemImage: "qrcode.viewfinder")
            .font(.system(size: 15, weight: .medium))
        }
        Text(model.session.serviceSuffix).font(.callout).foregroundStyle(.secondary)
      }
    } else if model.directOnly {
      VStack(spacing: 12) {
        Image(systemName: "antenna.radiowaves.left.and.right").font(.largeTitle)
        Text("Ready nearby").font(.headline)
        Text(model.session.serviceSuffix).font(.callout).foregroundStyle(.secondary)
      }
    } else if model.waitingForAwayQR {
      VStack(spacing: 16) {
        Image(systemName: "globe").font(.largeTitle)
        Text("Waiting for Tailscale").font(.headline)
        Button("Use Wi-Fi only") { model.preferAwayQR = false }.capsuleButton()
      }
    } else {
      Button("Show QR") { model.newInvite() }.controlSize(.large).capsuleButton()
    }
  }
  var networkState: some View {
    VStack(spacing: 14) {
      Image(systemName: model.paused ? "pause.circle" : "wifi").font(
        .system(size: 52, weight: .light))
      Text(model.paused ? "Remote access is off" : "Waiting for Wi-Fi").font(.title3.bold())
      Text(
        model.paused
          ? "Your paired devices are saved." : model.issue ?? "Looking for your local network…"
      )
      .multilineTextAlignment(.center).foregroundStyle(.white.opacity(0.65))
    }.padding(18)
  }
  var devices: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Saved Devices").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
      if model.phones.contains(where: { $0.canViewScreen }) && !CGPreflightScreenCaptureAccess() {
        Button("Allow Screen Recording") { model.requestScreenPermission() }
          .capsuleButton().help("Allow AirControl to share the display when you open Screen View.")
      }
      ScrollView {
        VStack(spacing: 12) {
          ForEach(model.phones.reversed()) { phone in
            let online = model.active.contains(phone.id)
            HStack(spacing: 11) {
              Image(
                systemName: phone.name == "iPhone"
                  ? "iphone" : phone.name == "iPad" ? "ipad" : "laptopcomputer"
              )
              .font(.title2).frame(width: 26)
              VStack(alignment: .leading, spacing: 4) {
                Text(phone.displayName).font(.headline).lineLimit(1).truncationMode(.middle)
                if online {
                  Text(
                    (model.sharingWith == phone.id ? "Viewing" : "Connected") + " · "
                      + phone.deviceTag
                  )
                  .foregroundStyle(model.sharingWith == phone.id ? Color.orange : Color.green)
                  .font(.caption.monospacedDigit()).lineLimit(1)
                } else {
                  Text(phone.added.formatted(date: .abbreviated, time: .shortened)).font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
                }
              }
              Spacer()
              Button {
                alias = phone.alias ?? ""
                pointer = phone.pointer == true
                editing = phone
              } label: {
                Image(systemName: "pencil").frame(width: 16, height: 20)
              }.capsuleButton().help("Edit device").accessibilityLabel("Edit " + phone.displayName)
            }.padding(.top, 4)
            Group {
              Toggle(
                isOn: Binding(
                  get: { phone.pointer == true },
                  set: { model.edit(phone, alias: phone.alias ?? "", pointer: $0) }
                )
              ) { Text("Mouse and keyboard").frame(maxWidth: .infinity, alignment: .leading) }
              Toggle(
                isOn: Binding(
                  get: { phone.canViewScreen },
                  set: { model.allowScreen(phone, $0) }
                )
              ) { Text("Screen View").frame(maxWidth: .infinity, alignment: .leading) }
              .disabled(phone.pointer != true)
              .help(
                "Allow this device to view the display under your pointer. Use only on trusted Wi-Fi."
              )
              Toggle(isOn: Binding(
                get: { phone.canUnlock },
                set: { model.allowUnlock(phone, $0) }
              )) { Text("Unlock Mac").frame(maxWidth: .infinity, alignment: .leading) }
              .disabled(!phone.canViewScreen)
              .help("Request sign-in with the Mac password. Enable Screen Sharing for your account in System Settings → General → Sharing.")
              Toggle(isOn: Binding(
                get: { phone.canUseSkydive },
                set: { enabled in
                  do { try model.session.allowSkydive(phone, enabled) }
                  catch { model.failure = true }
                }
              )) { Text("Skydive mic").frame(maxWidth: .infinity, alignment: .leading) }
              .disabled(phone.pointer != true)
              .help("Allow this phone to speak to ChatGPT Skydive when it’s listening on your Mac.")
            }.toggleStyle(.switch).controlSize(.small).font(.callout)
            Divider()
          }
        }
      }
      Text("Close this window to keep AirControl in the menu bar.").font(.callout).foregroundStyle(
        .white.opacity(0.65))
    }.padding(12)
  }
}

// This action is local to the Mac. A discovery advertisement has no privileges.
struct JoinPanel: View {
  @ObservedObject var model: AppModel
  let request: JoinRequest
  var body: some View {
    VStack(spacing: 13) {
      Image(
        systemName: request.name == "iPhone"
          ? "iphone" : request.name == "iPad" ? "ipad" : "laptopcomputer"
      )
      .font(.system(size: 45, weight: .regular))
      VStack(spacing: 4) {
        Text(request.name).font(.title2.bold())
        Text(request.address).font(.body.monospacedDigit()).foregroundStyle(.secondary)
      }
      Text("Allow this device to control your mouse, keyboard and media?")
        .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(
          maxWidth: 220)
      HStack(spacing: 12) {
        Button("Decline") { model.decide(request, allow: false) }.capsuleButton()
        Button("Allow") { model.decide(request, allow: true) }.buttonStyle(.borderedProminent)
          .buttonBorderShape(.capsule)
      }.controlSize(.large)
    }
  }
}
