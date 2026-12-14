import CryptoKit
import Darwin
import Foundation
import Security
import SystemConfiguration

// One registration and certificate per private address. Travelling between
// routers is a separate, persistent choice from renewing a home DHCP lease.
struct AutomaticHTTPS {
  static let port: UInt16 = 8429
  private let root: URL
  let ip: String
  // Only a hash of the system's network signature is stored. The signature
  // covers the router, not the Mac's DHCP lease. A subnet alone is ambiguous.
  private var home: URL { root.appendingPathComponent("HomeNetwork") }
  private var travel: URL { root.appendingPathComponent("FollowPrivateNetworks") }
  var followsNetworks: Bool {
    FileManager.default.fileExists(atPath: consent.path)
      && (try? Data(contentsOf: travel)) == Data("enabled".utf8)
  }
  func followNetworks(_ enabled: Bool) throws {
    if enabled {
      guard approved else { throw Failure.disabled }
      try Data("enabled".utf8).write(to: travel, options: .atomic)
    } else if FileManager.default.fileExists(atPath: travel.path) {
      try FileManager.default.removeItem(at: travel)
    }
  }
  static func fingerprint(_ lan: LAN) -> Data? {
    guard let store = SCDynamicStoreCreate(nil, "AirControl" as CFString, nil, nil),
      let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
      global["PrimaryInterface"] as? String == lan.interface,
      let service = global["PrimaryService"] as? String,
      let data = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(service)/IPv4" as CFString) as? [String: Any],
      data["InterfaceName"] as? String == lan.interface,
      (data["Addresses"] as? [String])?.contains(lan.ip) == true,
      let signature = data["NetworkSignature"] as? String, !signature.isEmpty,
      let router = data["Router"] as? String, lan.admits(router)
    else { return nil }
    return Data(SHA256.hash(data: Data((lan.interface + "/" + signature + "/" + router).utf8)))
  }
  func canRecover(_ lan: LAN, fingerprint: Data?) -> Bool {
    guard ip == lan.ip, let address = LAN.number(ip), LAN.isLocal(address),
      lan.mask != 0, lan.interface.hasPrefix("en"), Int(lan.interface.dropFirst(2)) != nil,
      let previous = try? String(contentsOf: consent, encoding: .utf8),
      let prior = LAN.number(previous), LAN.isLocal(prior), ip != previous
    else { return false }
    if followsNetworks { return true }
    guard let fingerprint, fingerprint.count == 32,
      let saved = try? Data(contentsOf: home), saved == fingerprint,
      lan.admits(previous)
    else { return false }
    return true
  }

  // Installed HTTPS apps can still authenticate over Away after their old
  // DNS address stops reaching the Mac. Never admit an arbitrary Origin.
  static func savedOrigins(support: URL) -> Set<String> {
    let root = directory(support)
    guard FileManager.default.fileExists(atPath: root.appendingPathComponent("ActiveAddress").path),
      let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
    else { return [] }
    var origins = Set<String>()
    for folder in folders where LAN.number(folder.lastPathComponent).map(LAN.isLocal) == true {
      let certs = folder.appendingPathComponent("certs")
      let names = (try? FileManager.default.contentsOfDirectory(atPath: certs.path)) ?? []
      for host in names where LocalServer.validAutomaticHost(host) {
        origins.insert("https://" + host + ":8429")
      }
    }
    return origins
  }
  private var consent: URL { root.appendingPathComponent("ActiveAddress") }
  var config: URL { root.appendingPathComponent(ip, isDirectory: true) }

  enum Failure: LocalizedError {
    case disabled, helper, issue, certificate, dns
    var errorDescription: String? {
      switch self {
      case .disabled: return "Enable automatic HTTPS on this Wi-Fi first."
      case .helper: return "Reinstall AirControl to restore the bundled HTTPS helper."
      case .issue: return "Couldn’t set up HTTPS. Check internet access and try again."
      case .certificate: return "This Mac couldn’t verify its HTTPS certificate."
      case .dns:
        return "This Wi-Fi can’t resolve the secure address yet. Try again or use local setup."
      }
    }
  }
  private static func directory(_ support: URL) -> URL {
    support.appendingPathComponent("AutomaticHTTPS", isDirectory: true)
  }
  init(support: URL, ip: String) {
    root = Self.directory(support)
    self.ip = ip
  }
  var approved: Bool {
    guard let address = LAN.number(ip), LAN.isLocal(address) else { return false }
    return (try? String(contentsOf: consent, encoding: .utf8)) == ip
  }
  var changedAddress: Bool {
    !approved && FileManager.default.fileExists(atPath: consent.path)
  }
  func enable(fingerprint: Data? = nil) throws {
    guard let address = LAN.number(ip), LAN.isLocal(address) else { throw Failure.disabled }
    let files = FileManager.default
    try files.createDirectory(
      at: config, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    if let fingerprint, fingerprint.count == 32 {
      try fingerprint.write(to: home, options: .atomic)
    } else if files.fileExists(atPath: home.path) {
      try files.removeItem(at: home)
    }
    try Data(ip.utf8).write(to: consent, options: .atomic)
  }
  static func disable(support: URL) throws {
    let root = directory(support)
    let consent = root.appendingPathComponent("ActiveAddress")
    let home = root.appendingPathComponent("HomeNetwork")
    let travel = root.appendingPathComponent("FollowPrivateNetworks")
    if FileManager.default.fileExists(atPath: travel.path) {
      try FileManager.default.removeItem(at: travel)
    }
    if FileManager.default.fileExists(atPath: consent.path) {
      try FileManager.default.removeItem(at: consent)
    }
    if FileManager.default.fileExists(atPath: home.path) {
      try FileManager.default.removeItem(at: home)
    }
  }

  struct Endpoint {
    let host: String
    let identity: SecIdentity
    let certificates: [SecCertificate]
    let digest: Data
  }

  // Only the signed helper shipped in our app is launched. It persists the
  // ACME account and registration locally, including across failed issuance.
  func prepare(
    renew: Bool,
    helper: URL? = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/lancert")
  ) throws -> Endpoint {
    guard approved else { throw Failure.disabled }
    if renew || (try? read()) == nil {
      guard let helper, FileManager.default.isExecutableFile(atPath: helper.path) else {
        throw Failure.helper
      }
      let job = Process()
      job.executableURL = helper
      job.arguments = ["--config-dir", config.path] + (renew ? ["renew"] : ["--accept-terms", ip])
      job.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
      job.standardInput = FileHandle.nullDevice
      job.standardOutput = FileHandle.nullDevice
      job.standardError = FileHandle.nullDevice
      try job.run()
      let timeout = DispatchWorkItem { if job.isRunning { job.terminate() } }
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 150, execute: timeout)
      job.waitUntilExit()
      timeout.cancel()
      guard job.terminationStatus == 0 else { throw Failure.issue }
    }
    guard approved else { throw Failure.disabled }
    let endpoint = try read()
    guard resolves(endpoint.host) else { throw Failure.dns }
    return endpoint
  }

  // Detect routers that filter public DNS answers pointing at private IPs.
  // Never advertise a QR code for a different machine.
  private func resolves(_ host: String) -> Bool {
    var hints = addrinfo()
    hints.ai_family = AF_INET
    hints.ai_socktype = SOCK_STREAM
    var result: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return false }
    defer { freeaddrinfo(first) }
    var entry = result
    while let item = entry?.pointee {
      guard let a = item.ai_addr else { return false }
      let value = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
      }
      guard value == LAN.number(ip) else { return false }
      entry = item.ai_next
    }
    return true
  }

  func read() throws -> Endpoint {
    let certs = config.appendingPathComponent("certs", isDirectory: true)
    let names = try FileManager.default.contentsOfDirectory(atPath: certs.path)
      .filter(LocalServer.validAutomaticHost)
    guard names.count == 1, let host = names.first else { throw Failure.certificate }
    let folder = certs.appendingPathComponent(host, isDirectory: true)
    let pem = try String(
      contentsOf: folder.appendingPathComponent("fullchain.pem"), encoding: .utf8)
    let chain = try pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst().map {
      item -> SecCertificate in
      guard let end = item.range(of: "-----END CERTIFICATE-----"),
        let der = Data(base64Encoded: item[..<end.lowerBound].filter { !$0.isWhitespace }),
        let certificate = SecCertificateCreateWithData(nil, der as CFData)
      else { throw Failure.certificate }
      return certificate
    }
    var result: SecTrust?
    guard let leaf = chain.first,
      SecTrustCreateWithCertificates(
        chain as CFArray, SecPolicyCreateSSL(true, host as CFString), &result) == errSecSuccess,
      let trust = result, SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
      SecTrustEvaluateWithError(trust, nil)
    else { throw Failure.certificate }

    // Lancert generates a unique P-256 key per installation. Import in
    // memory only and check it against the validated leaf.
    let keyPEM = try String(
      contentsOf: folder.appendingPathComponent("privkey.pem"), encoding: .utf8)
    let key = try P256.Signing.PrivateKey(pemRepresentation: keyPEM)
    let attrs =
      [
        kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
      ] as CFDictionary
    guard let privateKey = SecKeyCreateWithData(key.x963Representation as CFData, attrs, nil),
      let identity = SecIdentityCreate(nil, leaf, privateKey)
    else { throw Failure.certificate }
    return Endpoint(
      host: host, identity: identity, certificates: chain,
      digest: Data(SHA256.hash(data: Data(pem.utf8))))
  }
}
