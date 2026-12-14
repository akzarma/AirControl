import Cocoa
import SwiftUI

// A separate lifecycle from LAN and Voice. Turning off Away tears down all
// forwarded sockets as well as the child, without changing the system VPN.
final class Away: ObservableObject {
  enum Mode: String { case off, system, embedded }
  private static let preference = "aircontrol.away"
  @Published private(set) var mode = Mode(
    rawValue: UserDefaults.standard.string(forKey: preference) ?? "") ?? .off
  @Published private(set) var host: String? {
    didSet { if host != oldValue { onAvailabilityChange() } }
  }
  // A saved Home Screen app is still served from this origin while a
  // temporary VPN outage leaves only Wi-Fi working. Never advertise it as
  // an available private listener unless the helper is actually ready.
  private(set) var wifiClientHost: String?
  var onAvailabilityChange: () -> Void = {}
  @Published private(set) var message = ""
  @Published private(set) var login: URL?
  @Published private(set) var failed = false
  var origins: () -> Set<String> = { [] }
  private var job: Process?
  private var input: FileHandle?
  private var endpoint: LocalServer?
  private var retryAt = Date.distantPast
  private var waitingForNetwork = false
  private var failures = 0
  private var bindingKey: String { Self.preference + ".node." + mode.rawValue }
  private var originKey: String { bindingKey + ".origin" }
  var address: String? { host.map { "https://\($0):8430/" } }

  func select(_ choice: Mode) {
    stop()
    if choice == .off {
      UserDefaults.standard.removeObject(forKey: originKey)
      UserDefaults.standard.removeObject(forKey: bindingKey)
    }
    mode = choice
    UserDefaults.standard.set(choice.rawValue, forKey: Self.preference)
    failures = 0
  }

  func stop() {
    wifiClientHost = nil
    stopService()
  }

  private func stopService() {
    endpoint?.stop()
    endpoint = nil
    let previous = job
    job = nil
    try? input?.close()
    input = nil
    if let previous, previous.isRunning { previous.terminate() }
    retryAt = .distantPast
    waitingForNetwork = false
    host = nil
    login = nil
    message = ""
    failed = false
  }

  // Bypass only the transient offline backoff on wake or interface change.
  // Sign-in, account binding and certificate errors keep their own policy.
  func networkChanged() {
    if waitingForNetwork { retryAt = .distantPast }
  }

  func startIfNeeded(session: Pairing, web: URL, support: URL) {
    guard mode != .off, endpoint == nil, Date() >= retryAt else { return }
    // A cold start with the VPN offline must still recognize an installed
    // Home Screen origin. Never mark the VPN itself ready from disk.
    if wifiClientHost == nil, UserDefaults.standard.string(forKey: bindingKey) != nil,
      let name = UserDefaults.standard.string(forKey: originKey), LocalServer.validAwayHost(name) {
      wifiClientHost = name
    }
    failed = false
    waitingForNetwork = false
    message = "Connecting to Tailscale…"
    let token = Invite.token()
    do {
      let loopback = LAN(ip: "127.0.0.1", mask: .max, interface: "lo0", host: "localhost")
      let server = try LocalServer(
        lan: loopback, port: 0, web: web, engine: session, bridgeToken: token)
      server.roamingOrigins = origins
      endpoint = server
      server.start { [weak self, weak server] issue in
        guard let self, let server, self.endpoint === server else { return }
        guard issue == nil, let port = server.boundPort, port != 0 else {
          self.fail("start")
          return
        }
        guard self.job == nil else { return }
        let directory = support.appendingPathComponent("Tailnet", isDirectory: true)
        self.launch([
          "mode": self.mode.rawValue, "dir": directory.path, "secret": token, "port": Int(port),
          "name": "aircontrol-" + session.serviceSuffix.suffix(6).lowercased(),
          "binding": UserDefaults.standard.string(forKey: self.bindingKey) ?? "",
        ])
      }
    } catch { fail("start") }
  }

  private func launch(_ config: [String: Any]) {
    let child = Process(), pipe = Pipe(), output = Pipe()
    child.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AirControlAway")
    child.environment = [
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
      "TMPDIR": NSTemporaryDirectory(), "TS_NO_LOGS_NO_SUPPORT": "true",
    ]
    child.standardInput = pipe
    child.standardOutput = output
    child.standardError = FileHandle.nullDevice
    job = child
    input = pipe.fileHandleForWriting
    do {
      let data = try JSONSerialization.data(withJSONObject: config)
      try child.run()
      try pipe.fileHandleForWriting.write(contentsOf: data + Data([10]))
    } catch {
      fail("start")
      return
    }
    // Keep stdin open as a lifetime signal. No credentials or login URLs
    // in command-line arguments, user defaults, or diagnostic logs.
    DispatchQueue.global(qos: .utility).async { [weak self, child] in
      var buffer = Data()
      while true {
        let part = output.fileHandleForReading.availableData
        guard !part.isEmpty else { break }
        buffer.append(part)
        if buffer.count > 16384 { break }
        while let end = buffer.firstIndex(of: 10) {
          let data = buffer[..<end]
          buffer.removeSubrange(...end)
          guard let info = try? JSONDecoder().decode([String: String].self, from: data),
            let status = info["status"], let value = info["value"]
          else { continue }
          DispatchQueue.main.async { [weak self] in
            guard let self, self.job === child else { return }
            self.accept(status, value)
          }
        }
      }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.job === child else { return }
        self.fail("start")
      }
    }
  }

  private func accept(_ status: String, _ value: String) {
    switch status {
    case "login":
      guard mode == .embedded, let url = URL(string: value), url.scheme == "https",
        url.host == "login.tailscale.com", url.user == nil, url.password == nil, url.port == nil
      else { return fail("signin") }
      login = url
      message = "Sign in with the same Tailscale account as your iPhone."
    case "binding":
      UserDefaults.standard.set(value, forKey: bindingKey)
    case "securing":
      login = nil
      message = "Preparing your private HTTPS address…"
    case "ready":
      guard endpoint?.activateBridge(value) == true else { return fail("https") }
      wifiClientHost = value
      UserDefaults.standard.set(value, forKey: originKey)
      host = value
      failures = 0
      message = ""
    default: fail(status)
    }
  }

  private func fail(_ code: String) {
    if code == "offline" || code == "start" {
      stopService()
    } else {
      if ["changed", "owner", "signin", "storage"].contains(code) {
        UserDefaults.standard.removeObject(forKey: originKey)
      }
      stop()
    }
    failed = true
    failures += 1
    switch code {
    case "offline": message = mode == .system
      ? "Connect Tailscale on this Mac or use the built-in option." : "Waiting for Tailscale."
    case "signin": message = "Sign-in didn’t finish. Try again."
    case "https": message = "Enable MagicDNS and HTTPS Certificates in Tailscale DNS."
    case "certificate": message = "Couldn’t get a certificate. Check HTTPS in Tailscale DNS."
    case "changed": message = "Tailscale account or Mac changed. Turn off Away, then reconnect."
    case "owner": message = "Use a personal Tailscale device without tags."
    case "busy": message = "Tailscale port 8430 is in use."
    case "storage": message = "Can’t save the Tailscale device on this Mac."
    default: message = "Couldn’t start Away. Try again."
    }
    switch code {
    case "offline":
      waitingForNetwork = true
      retryAt = Date().addingTimeInterval(Double(min(15, 5 * failures)))
    case "changed", "owner", "signin", "storage": retryAt = .distantFuture
    case "certificate", "https": retryAt = Date().addingTimeInterval(900)
    default: retryAt = Date().addingTimeInterval(Double(min(60, 5 * failures)))
    }
  }
}
