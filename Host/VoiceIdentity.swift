import CryptoKit
import Foundation
import Security

// The signing authority is unique to this Mac. Its signing key is used once
// to issue a single server certificate for the Bonjour name, then discarded.
// Only the public certificate may be downloaded, during the Mac setup sheet.
@available(macOS 15.0, *)
struct VoiceIdentity {
  let identity: SecIdentity
  let certificate: Data
  let expires: Date
  var name: String {
    guard let root = SecCertificateCreateWithData(nil, certificate as CFData),
      let name = SecCertificateCopySubjectSummary(root)
    else { return "AirControl Voice" }
    return name as String
  }
  var fingerprint: String {
    SHA256.hash(data: certificate).map { String(format: "%02X", $0) }.joined(separator: ":")
  }
  private struct Saved: Codable {
    let host: String
    let certificate: Data
    let archive: Data
    let passphrase: String
    let expires: Date
  }
  enum Failure: LocalizedError {
    case host, issue, renew
    var errorDescription: String? {
      switch self {
      case .host: return "A Bonjour name ending in .local is required for Voice."
      case .issue: return "AirControl couldn’t create the secure voice address."
      case .renew:
        return
          "The Mac name changed or the certificate expired. Renew the voice address and remove the old certificate from your phone."
      }
    }
  }
  init(host: String, folder: URL, renew: Bool = false) throws {
    guard host.hasSuffix(".local"), (1...63).contains(host.dropLast(6).count),
      host.dropLast(6).utf8.allSatisfy({
        (97...122).contains($0) || (48...57).contains($0) || $0 == 45
      })
    else { throw Failure.host }
    let url = folder.appendingPathComponent("VoiceIdentity.json")
    let saved: Saved
    if FileManager.default.fileExists(atPath: url.path) && !renew {
      saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: url))
      guard saved.host == host && saved.expires > Date() else { throw Failure.renew }
    } else {
      saved = try Self.issue(host: host, folder: folder)
    }
    var items: CFArray?
    let options =
      [
        kSecImportExportPassphrase as String: saved.passphrase,
        kSecImportToMemoryOnly as String: true,
      ] as CFDictionary
    guard SecPKCS12Import(saved.archive as CFData, options, &items) == errSecSuccess,
      let row = (items as? [[String: Any]])?.first, let id = row[kSecImportItemIdentity as String],
      CFGetTypeID(id as CFTypeRef) == SecIdentityGetTypeID()
    else { throw Failure.issue }
    identity = id as! SecIdentity
    certificate = saved.certificate
    expires = saved.expires
    if renew || !FileManager.default.fileExists(atPath: url.path) {
      try JSONEncoder().encode(saved).write(to: url, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
  }
  private static func issue(host: String, folder: URL) throws -> Saved {
    let files = FileManager.default
    let stage = folder.appendingPathComponent("Voice-" + UUID().uuidString, isDirectory: true)
    try files.createDirectory(
      at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? files.removeItem(at: stage) }
    let pass = UUID().uuidString + UUID().uuidString
    let suffix = String(UUID().uuidString.prefix(6))
    let settings = """
      [req]
      distinguished_name=dn
      prompt=no
      [dn]
      CN=AirControl Voice \(suffix)
      [root]
      basicConstraints=critical,CA:TRUE,pathlen:0
      keyUsage=critical,keyCertSign,cRLSign
      subjectKeyIdentifier=hash
      [server]
      basicConstraints=critical,CA:FALSE
      extendedKeyUsage=serverAuth
      keyUsage=critical,digitalSignature,keyEncipherment
      subjectAltName=DNS:\(host)
      authorityKeyIdentifier=keyid
      subjectKeyIdentifier=hash
      """
    try settings.write(
      to: stage.appendingPathComponent("request.cnf"), atomically: true, encoding: .utf8)
    func run(_ arguments: [String], input: Data? = nil, collect: Bool = false) throws -> Data {
      let job = Process()
      job.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
      job.currentDirectoryURL = stage
      job.arguments = arguments
      job.environment = ["PATH": "/usr/bin:/bin"]
      let output = Pipe()
      let incoming = Pipe()
      job.standardOutput = collect ? output.fileHandleForWriting : FileHandle.nullDevice
      job.standardInput = incoming.fileHandleForReading
      job.standardError = FileHandle.nullDevice
      try job.run()
      if collect { output.fileHandleForWriting.closeFile() }
      incoming.fileHandleForReading.closeFile()
      if let input { incoming.fileHandleForWriting.write(input) }
      incoming.fileHandleForWriting.closeFile()
      let data = collect ? output.fileHandleForReading.readDataToEndOfFile() : Data()
      job.waitUntilExit()
      guard job.terminationStatus == 0 else { throw Failure.issue }
      return data
    }
    // The root private key only traverses anonymous pipes.
    var root = try run(["genrsa", "2048"], collect: true)
    defer { root.resetBytes(in: 0..<root.count) }
    _ = try run(
      [
        "req", "-x509", "-new", "-sha256", "-key", "/dev/stdin", "-config", "request.cnf",
        "-extensions", "root", "-days", "365", "-out", "root.pem",
      ], input: root)
    _ = try run([
      "req", "-new", "-nodes", "-newkey", "rsa:2048", "-keyout", "leaf.key", "-out", "leaf.csr",
      "-subj", "/CN=" + host, "-config", "request.cnf",
    ])
    _ = try run(
      [
        "x509", "-req", "-sha256", "-in", "leaf.csr", "-CA", "root.pem", "-CAkey", "/dev/stdin",
        "-CAcreateserial", "-extfile", "request.cnf", "-extensions", "server", "-days", "364",
        "-out", "leaf.pem",
      ], input: root)
    let certificate = try run(["x509", "-in", "root.pem", "-outform", "DER"], collect: true)
    let archive = try run(
      ["pkcs12", "-export", "-inkey", "leaf.key", "-in", "leaf.pem", "-passout", "stdin"],
      input: Data((pass + "\n").utf8), collect: true)
    return Saved(
      host: host, certificate: certificate, archive: archive, passphrase: pass,
      expires: Date().addingTimeInterval(363 * 86400))
  }
}
