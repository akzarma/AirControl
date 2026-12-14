import CryptoKit
import Foundation
import Darwin
import dnssd

// This lane is independent of Voice, certificate provisioning and Away.
// Advertise one app-specific Bonjour hostname on the active interface,
// so neither the router's lease nor the Mac's display name is its identity.
final class WiFiRoute {
  private var registration: DNSServiceRef?
  private var process: Process?
  private var input: FileHandle?
  private var local: LocalServer?
  private var network: LAN?
  private var retryAt = Date.distantPast
  private weak var session: Pairing?
  private var readyBy = Date.distantFuture
  static func alias(_ session: Pairing) -> String {
    let tag = SHA256.hash(data: Data(session.publicKey.utf8)).prefix(10)
      .map { String(format: "%02x", $0) }.joined()
    return "aircontrol-" + tag + ".local"
  }

  func stop() {
    if let registration { DNSServiceRefDeallocate(registration) }
    registration = nil
    session?.wifiRoute = nil
    network = nil
    local?.stop()
    local = nil
    let old = process
    process = nil
    try? input?.close()
    input = nil
    if let old, old.isRunning { old.terminate() }
  }

  private func failed() {
    stop()
    retryAt = Date().addingTimeInterval(6)
  }

  private func advertise(_ alias: String, _ lan: LAN) {
    let index = if_nametoindex(lan.interface)
    var service: DNSServiceRef?
    var address = in_addr()
    guard index != 0, inet_pton(AF_INET, lan.ip, &address) == 1,
      DNSServiceCreateConnection(&service) == kDNSServiceErr_NoError, let service
    else { return }
    var record: DNSRecordRef?
    let result = DNSServiceRegisterRecord(service, &record, DNSServiceFlags(kDNSServiceFlagsUnique),
      index, alias + ".", UInt16(kDNSServiceType_A), UInt16(kDNSServiceClass_IN),
      4, &address, 15, { _, _, _, _, _ in }, nil)
    if result == kDNSServiceErr_NoError, DNSServiceSetDispatchQueue(service, .main) == kDNSServiceErr_NoError {
      registration = service
    } else {
      DNSServiceRefDeallocate(service)
    }
  }

  func maintain(_ lan: LAN, _ session: Pairing, _ web: URL, _ support: URL,
    helper: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AirControlWiFi"),
    origins: @escaping () -> Set<String>
  ) {
    if network == lan {
      if Date() >= readyBy, session.wifiRoute == nil { failed() }
      return
    }
    if network != nil { stop() }
    guard Date() >= retryAt else { return }
    let name = Self.alias(session)
    let token = Invite.token()
    do {
      let server = try LocalServer(
        lan: LAN(ip: "127.0.0.1", mask: .max, interface: "lo0", host: "localhost"),
        port: 0, web: web, engine: session, bridgeToken: token)
      guard server.activateWiFi(name) else { return failed() }
      network = lan
      self.session = session
      readyBy = Date().addingTimeInterval(15)
      local = server
      server.roamingOrigins = origins
      server.start { [weak self, weak server] error in
        guard let self, let server, self.local === server else { return }
        guard error == nil, let port = server.boundPort else { return self.failed() }
        guard self.process == nil else { return }
        self.advertise(name, lan)
        let config: Fields = [
          "name": name, "bonjour": lan.host, "ip": lan.ip, "mask": lan.mask,
          "dir": support.appendingPathComponent("WiFi", isDirectory: true).path,
          "port": Int(port), "secret": token,
        ]
        self.launch(helper, config, lan, name)
      }
    } catch { failed() }
  }

  private struct Pins: Decodable {
    let First: Int
    let Hashes: String
  }

  private func launch(_ executable: URL, _ config: Fields, _ lan: LAN, _ name: String) {
    let child = Process(), incoming = Pipe(), outgoing = Pipe()
    child.executableURL = executable
    child.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
    child.standardInput = incoming
    child.standardOutput = outgoing
    child.standardError = FileHandle.nullDevice
    process = child
    input = incoming.fileHandleForWriting
    do {
      try child.run()
      try incoming.fileHandleForWriting.write(contentsOf: json(config) + Data([10]))
    } catch { return failed() }

    DispatchQueue.global(qos: .utility).async { [weak self, child] in
      var buffer = Data()
      while true {
        let part = outgoing.fileHandleForReading.availableData
        guard !part.isEmpty else { break }
        buffer.append(part)
        if buffer.count > 16384 { break }
        while let end = buffer.firstIndex(of: 10) {
          let record = buffer[..<end]
          buffer.removeSubrange(...end)
          guard let pins = try? JSONDecoder().decode(Pins.self, from: record),
            pins.First > 0, let data = Data(base64Encoded: pins.Hashes), data.count == 160 * 32
          else { continue }
          let stamp = SHA256.hash(data: data + Data(lan.host.utf8)).prefix(12)
            .map { String(format: "%02x", $0) }.joined()
          DispatchQueue.main.async { [weak self] in
            guard let self, self.process === child else { return }
            self.session?.wifiRoute = ["name": name, "bonjour": lan.host, "stamp": stamp,
              "first": pins.First, "hashes": pins.Hashes]
          }
        }
      }
      DispatchQueue.main.async { [weak self] in
        if let self, self.process === child { self.failed() }
      }
    }
  }
}
