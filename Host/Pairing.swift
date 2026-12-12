import CryptoKit
import Foundation

struct Peer: Codable, Equatable, Identifiable {
  let id: String  // Canonical Base64 of the client public key
  let name: String
  let added: Date
  var alias: String?
  var pointer: Bool?
  var displayName: String { alias ?? name }
}

struct Approval: Codable {
  var key: Data
  var phones: [Peer]
}

struct Invite {
  let pin = String(format: "%06d", Int.random(in: 0...999999))
  let ticket = Self.token()
  // A separate one-use handle for the Home Screen app. It expires and is
  // invalidated with the original invite, including if Safari pairs first.
  let home = Self.token()
  private static func token() -> String {
    Data((0..<24).map { _ in UInt8.random(in: .min ... .max) })
      .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
        of: "/", with: "_")
  }
  let deadline = ProcessInfo.processInfo.systemUptime + 120
  var remaining: Int { max(0, Int(ceil(deadline - ProcessInfo.processInfo.systemUptime))) }
}

struct Wire: Decodable {
  let key: String
  let box: String
}

struct Message: Decodable {
  let t: Double
  let op: String
  var proof: String?
  var device: String?
  var value: Int?
  var confirmation: String?
  var text: String?
  var special: String?
  var audio: String?
  var target: String?
  var x: Int?
  var y: Int?
  var pointer: Bool { ["move", "click", "secondary", "scroll", "probe"].contains(op) }
}

typealias Fields = [String: Any]
func json(_ fields: Fields) -> Data {
  (try? JSONSerialization.data(withJSONObject: fields)) ?? Data("{}".utf8)
}

// Accessed only on the main queue. An install stores its own key and approved
// public keys. No phone private key or reusable pairing code is sent or stored here.
final class Pairing {
  private let path: URL
  private let identity: Curve25519.KeyAgreement.PrivateKey
  private let salt = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
  private(set) var phones: [Peer]
  private(set) var invite: Invite?
  private var attempts = 0
  private var tried: [Data: Double] = [:]
  private var purgeAt = 0.0
  private var buckets = [String: (start: Double, count: Int)]()
  private var derived = [String: (command: SymmetricKey, reply: SymmetricKey)]()
  private var clears: [String: (code: String, target: String, until: Double)] = [:]
  private var locks: [String: (code: String, until: Double)] = [:]
  private(set) var lastSeen: [String: Double] = [:]
  var change: () -> Void = {}
  var available = true
  var state: () -> Fields = { [:] }
  var keyboardTarget: () -> Fields = { [:] }
  var voice: (Message, UUID, String) -> Fields = { _, _, _ in ["error": "Voice is off on your Mac."]
  }
  var voiceEnded: (UUID) -> Void = { _ in }
  var perform: (Message) -> String? = { _ in "Not available." }
  var now: Double { ProcessInfo.processInfo.systemUptime }
  var publicKey: String { identity.publicKey.rawRepresentation.base64EncodedString() }
  var advertisedKey: String {
    publicKey.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  init(folder: URL) throws {
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    path = folder.appendingPathComponent("AirControl.json")
    if FileManager.default.fileExists(atPath: path.path) {
      let saved = try JSONDecoder().decode(Approval.self, from: Data(contentsOf: path))
      identity = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: saved.key)
      phones = saved.phones
    } else {
      identity = Curve25519.KeyAgreement.PrivateKey()
      phones = []
      try commit([])
    }
  }
  private func commit(_ list: [Peer]) throws {
    let data = try JSONEncoder().encode(Approval(key: identity.rawRepresentation, phones: list))
    try data.write(to: path, options: [.atomic])
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    phones = list
  }
  func begin() {
    guard available else { return }
    invite = Invite()
    attempts = 0
    change()
  }
  func close() {
    invite = nil
    change()
  }
  func edit(_ id: String, alias: String, pointer: Bool) throws {
    var list = phones
    guard let i = list.firstIndex(where: { $0.id == id }) else { return }
    let name = String(alias.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
    list[i].alias = name.isEmpty ? nil : name
    clears[id] = nil
    list[i].pointer = pointer
    try commit(list)
    change()
  }
  func revoke(_ id: String) throws {
    try commit(phones.filter { $0.id != id })
    derived[id] = nil
    buckets[id] = nil
    clears[id] = nil
    locks[id] = nil
    lastSeen[id] = nil
    change()
  }
  func resetConnection() {
    clears.removeAll()
    locks.removeAll()
    lastSeen.removeAll()
    close()
  }
  func hello(ui: String) -> Data {
    json(["key": publicKey, "salt": salt.base64EncodedString(), "clock": now, "v": 1, "ui": ui])
  }

  // Every command and response has its own direction key, fresh nonce and
  // authenticated request nonce. A fresh salt at each launch separates epochs.
  func handle(
    _ input: Data, stream: Bool = false, voiceID: UUID? = nil,
    home: String? = nil, install: ((String, Int) -> Void)? = nil
  ) -> (Int, Data) {
    let tick = now
    guard available else { return (503, Data()) }
    do {
      let wire = try JSONDecoder().decode(Wire.self, from: input)
      guard let raw = Data(base64Encoded: wire.key), raw.count == 32,
        raw.base64EncodedString() == wire.key,
        let packet = Data(base64Encoded: wire.box), packet.count >= 29
      else { return (400, Data()) }
      let approved = phones.contains { $0.id == wire.key }
      if stream && !approved { return (403, Data()) }
      let bucket = approved ? wire.key : "pending"
      var window = buckets[bucket] ?? (start: tick, count: 0)
      if tick - window.start >= 1 { window = (tick, 0) }
      guard window.count < (approved ? 185 : 30) else { return (429, Data()) }
      window.count += 1
      buckets[bucket] = window
      // Cache keys for approved peers only, for the lifetime of this process.
      let keys: (command: SymmetricKey, reply: SymmetricKey)
      if let cached = derived[wire.key] {
        keys = cached
      } else {
        let client = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: raw)
        let shared = try identity.sharedSecretFromKeyAgreement(with: client)
        let context = Data("AirControl/v1".utf8) + identity.publicKey.rawRepresentation + raw
        func key(_ dir: String) -> SymmetricKey {
          shared.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: salt,
            sharedInfo: context + Data(dir.utf8), outputByteCount: 32)
        }
        keys = (key("command"), key("reply"))
        if approved { derived[wire.key] = keys }
      }
      let box = try ChaChaPoly.SealedBox(combined: packet)
      let plain = try ChaChaPoly.open(box, using: keys.command)
      let msg = try JSONDecoder().decode(Message.self, from: plain)
      let nonce = Data(packet.prefix(12))
      if tick >= purgeAt {
        tried = tried.filter { $0.value > tick }
        purgeAt = tick + 1
      }
      let audio = ["voiceStart", "voiceAudio", "voiceEnd"].contains(msg.op)
      guard stream == (msg.pointer || audio), audio == (voiceID != nil) else {
        return (400, Data())
      }
      let skew = stream ? 0.45 : 6.0
      guard abs(tick - msg.t) <= skew, tried[raw + nonce] == nil else { return (409, Data()) }
      tried[raw + nonce] = tick + 2 * skew + 0.1
      let reply: Fields
      if let voiceID {
        guard let phone = phones.first(where: { $0.id == wire.key }), phone.pointer == true else {
          return (403, Data())
        }
        lastSeen[wire.key] = now
        reply = voice(msg, voiceID, wire.key)
      } else {
        if msg.op == "prepareInstall" {
          guard let install, let code = invite, code.remaining > 0, msg.proof == code.ticket else {
            return (403, Data())
          }
          install(code.home, code.remaining)
          reply = ["ok": true]
        } else if msg.op == "pair" && msg.confirmation == "home" {
          install?("", 0)
          if let code = invite, code.remaining > 0, home == code.home, install != nil {
            var request = msg
            request.proof = code.ticket
            reply = route(request, wire.key)
          } else {
            reply = ["error": "expired"]
          }
        } else {
          reply = route(msg, wire.key)
        }
      }
      let sealed = try ChaChaPoly.seal(json(reply), using: keys.reply, authenticating: nonce)
      return (200, sealed.combined)
    } catch { return (400, Data()) }
  }
  private func route(_ m: Message, _ id: String) -> Fields {
    if m.op == "pair" && !phones.contains(where: { $0.id == id }) {
      guard let code = invite, code.remaining > 0 else { return ["error": "expired"] }
      guard let proof = m.proof, proof == code.pin || proof == code.ticket else {
        attempts += 1
        if attempts >= 5 {
          close()
          return ["error": "expired"]
        }
        return ["error": "wrong"]
      }
      guard phones.count < 12 else { return ["error": "limit"] }
      let label =
        ["iPhone", "iPad", "Mac", "Browser"].contains(m.device ?? "") ? m.device! : "Browser"
      do { try commit(phones + [Peer(id: id, name: label, added: Date(), pointer: true)]) } catch {
        return ["error": "storage"]
      }
      close()
    }
    guard let phone = phones.first(where: { $0.id == id }) else { return ["error": "unpaired"] }
    lastSeen[id] = now
    if m.op == "keyboardTarget" || m.op == "type" {
      guard phone.pointer == true else {
        return ["error": "Enable mouse and keyboard for this iPhone on your Mac."]
      }
      if m.op == "keyboardTarget" { return keyboardTarget() }
      let pending = clears.removeValue(forKey: id)
      if m.special == "clearAll" {
        let current = keyboardTarget()
        guard m.text == nil, let target = m.target, target == current["target"] as? String,
          current["editable"] as? Bool == true
        else { return ["error": "Click the same text field on your Mac."] }
        if m.confirmation == nil {
          let code = UUID().uuidString
          clears[id] = (code, target, now + 4)
          return ["confirmation": code]
        }
        guard let pending, pending.code == m.confirmation, pending.target == target,
          pending.until >= now
        else { return ["error": "Clear canceled. Tap Clear All twice to try again."] }
      }
      if let issue = perform(m) { return ["error": issue] }
      return ["ok": true]
    }
    if m.pointer {
      guard phone.pointer == true else { return ["error": "pointer"] }
      if m.op != "probe", let error = perform(m) { return ["error": error] }
      return ["ok": true]
    }
    if m.op == "forget" {
      do {
        try revoke(id)
        return ["ok": true]
      } catch { return ["error": "storage"] }
    }
    if m.op == "prepareLock" {
      let value = UUID().uuidString
      locks[id] = (value, now + 18)
      return ["confirmation": value]
    }
    if m.op == "lock" {
      guard let challenge = locks.removeValue(forKey: id), challenge.until >= now,
        m.confirmation == challenge.code
      else { return ["error": "confirm"] }
    }
    var error: String?
    if m.op != "state" && m.op != "pair" { error = perform(m) }
    var result = state()
    result["pointer"] = phone.pointer == true
    result["device"] = phone.displayName
    if let e = error { result["error"] = e }
    return result
  }
}
