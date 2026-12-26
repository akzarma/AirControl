import CryptoKit
import Foundation

struct Peer: Codable, Equatable, Identifiable {
  let id: String  // Canonical Base64 of the client public key
  let name: String
  let added: Date
  var alias: String?
  var pointer: Bool?
  // Nearby devices can join automatically. Sending instructions to an
  // active agent requires a separate grant for this phone.
  var skydiveMic: Bool?
  var canUseSkydive: Bool { pointer == true && skydiveMic == true }
  // Only new enrollments receive the default. Codable keeps a missing
  // value on an older device off, including earlier Stop Sharing choices.
  var screenView: Bool? = true
  var canViewScreen: Bool { pointer == true && screenView == true }
  var deviceTag: String {
    SHA256.hash(data: Data(id.utf8)).prefix(3).map { String(format: "%02X", $0) }.joined()
  }
  // Safari and its Home Screen install have independent keys but share
  // one entry, one set of permissions and one revocation on the Mac.
  // New devices may request Apple sign-in. An absent field on a device
  // saved by an older build preserves its prior individual choice.
  var signInByDefault: Bool? = true
  var unlockKey: String?
  var unlockDevice: String { homeKey ?? id }
  var canUnlock: Bool {
    guard canViewScreen else { return false }
    if let unlockKey { return unlockKey == unlockDevice }
    return signInByDefault == true
  }
  func permitsSignIn(_ key: String) -> Bool { canUnlock && key == unlockDevice }
  mutating func setSignIn(_ enabled: Bool) {
    signInByDefault = false
    unlockKey = enabled ? unlockDevice : nil
  }
  var homeKey: String?
  var installDigest: Data?
  func owns(_ key: String) -> Bool { id == key || homeKey == key }
  var displayName: String { alias ?? name }
}

struct Approval: Codable {
  var key: Data
  var phones: [Peer]
  var automaticNearby: Bool?
}

struct Invite {
  let ticket = Self.token()
  static func token() -> String {
    Data((0..<24).map { _ in UInt8.random(in: .min ... .max) })
      .base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(
        of: "/", with: "_")
  }
}

struct JoinRequest: Equatable, Identifiable {
  let id: String
  let name: String
  let address: String
  var direct = false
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
  var keystrokes: Bool?
  var audio: String?
  var voiceMode: String?
  var screenPreview: Bool?
  var screenAway: Bool?
  var screenCursor: Bool?
  var keyCode: Int?
  var keyModifiers: Int?
  var target: String?
  var wifiStamp: String?
  var signInID: String?
  var x: Int?
  var y: Int?
  var drag: Bool { ["dragStart", "dragMove", "dragEnd"].contains(op) }
  var pointer: Bool { drag || ["move", "click", "secondary", "scroll", "probe", "screenKey", "swipe"].contains(op) }
}

enum ScreenQuality {
  case normal, away, voice
}

typealias Fields = [String: Any]
func json(_ fields: Fields) -> Data {
  (try? JSONSerialization.data(withJSONObject: fields)) ?? Data("{}".utf8)
}

// Apple's sharing connection and the Mac's lock state are independent.
// Only the login phase carries display or input. Foreground controls use
// the normal AirControl channel, never the desktop sharing stream.
enum SharingPhase { case login, controls, ended }
struct SignInConnection {
  let stream: UUID
  let key: String
  let deadline: Double
  private(set) var phase = SharingPhase.login
  private var foregroundUntil: Double?

  init(stream: UUID, key: String, now: Double) {
    self.stream = stream
    self.key = key
    self.deadline = now + 90
  }
  mutating func update(now: Double, locked: Bool?, foreground: Bool = false) -> SharingPhase {
    guard let locked, phase != .ended,
      phase != .login || now < deadline,
      foregroundUntil.map({ now < $0 }) ?? true
    else { phase = .ended; return phase }
    // A phone can attest that Screen Sharing connected only while this
    // console is still locked. Never adopt a later, unrelated unlock.
    if foreground && (locked || foregroundUntil != nil) { foregroundUntil = now + 8 }
    if locked {
      if phase == .controls { phase = .ended }
    } else {
      phase = foregroundUntil == nil ? .ended : .controls
    }
    return phase
  }
}

// Accessed only on the main queue. An install stores its own key and approved
// public keys. No phone private key or reusable pairing code is sent or stored here.
final class Pairing {
  private let path: URL
  private let identity: Curve25519.KeyAgreement.PrivateKey
  private let salt = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
  private var lastDownload: [String: Double] = [:]
  private(set) var phones: [Peer]
  private(set) var automaticNearby = true
  private(set) var invite: Invite?
  var computerName = "Mac"
  // This label is scoped to our Bonjour service. Never pass a nil service
  // name to DNSServiceRegister, which can rename the computer on conflict.
  private(set) lazy var serviceSuffix: String = {
    let tag = SHA256.hash(data: identity.publicKey.rawRepresentation)
      .prefix(3).map { String(format: "%02X", $0) }.joined()
    return "Air Control " + tag
  }()
  var displayName: String { computerName + " · " + serviceSuffix }
  var serviceName: String {
    // Keep the suffix intact even when a very long Unicode name would
    // otherwise exceed Bonjour's 63-byte service-instance limit.
    let suffix = " · " + serviceSuffix
    var base = ""
    for glyph in computerName where !glyph.isNewline && glyph != "\0" {
      if base.utf8.count + glyph.utf8.count + suffix.utf8.count > 63 { break }
      base.append(glyph)
    }
    base = base.trimmingCharacters(in: .whitespacesAndNewlines)
    return (base.isEmpty ? "Mac" : base) + suffix
  }
  var nearby: [[String: String]] = []
  private(set) var request: JoinRequest?
  private var requestSeen = 0.0
  private var tried: [Data: Double] = [:]
  private var purgeAt = 0.0
  private var buckets = [String: (start: Double, count: Int)]()
  private var derived = [String: (command: SymmetricKey, reply: SymmetricKey)]()
  private var clears: [String: (code: String, target: String, until: Double)] = [:]
  private var locks: [String: (code: String, until: Double)] = [:]
  // nil means unavailable or another account owns the console.
  var consoleLock: () -> Bool? = { nil }
  private var sharing: SignInConnection? {
    didSet { if sharing?.stream != oldValue?.stream { sharingChanged?(sharing != nil) } }
  }
  var sharingChanged: ((Bool) -> Void)?
  private var lastSharing = -Double.infinity
  func sharingPhase(_ stream: UUID, foreground: Bool = false) -> SharingPhase {
    guard var active = sharing, active.stream == stream else { return .ended }
    guard available, phones.contains(where: { $0.permitsSignIn(active.key) }) else {
      sharing = nil
      return .ended
    }
    let phase = active.update(now: now, locked: consoleLock(), foreground: foreground)
    sharing = phase == .ended ? nil : active
    return phase
  }
  func stopSignIn() { sharing = nil }
  func endSharing(_ stream: UUID) {
    if sharing?.stream == stream { sharing = nil }
  }
  func allowUnlock(_ phone: Peer, _ enabled: Bool) throws {
    try setSignIn([phone], enabled)
  }
  func allowSkydive(_ phone: Peer, _ enabled: Bool) throws {
    var list = phones
    guard let i = list.firstIndex(where: { $0.id == phone.id && $0.added == phone.added }),
      !enabled || list[i].pointer == true else { return }
    list[i].skydiveMic = enabled
    try commit(list)
    change()
  }
  func setSignIn(_ selection: [Peer], _ enabled: Bool) throws {
    // An owner can enable a snapshot of existing devices with one local
    // confirmation. A device added or replaced during approval is excluded.
    var list = phones
    for phone in selection {
      guard let i = list.firstIndex(where: { $0.id == phone.id }),
            !enabled || (list[i].canViewScreen && list[i].unlockDevice == phone.unlockDevice &&
              list[i].added == phone.added && list[i].signInByDefault == phone.signInByDefault)
      else { continue }
      list[i].setSignIn(enabled)
    }
    guard list != phones else { return }
    try commit(list)
    change()
  }
  private(set) var lastSeen: [String: Double] = [:]
  var change: () -> Void = {}
  var openAway: () -> Void = {}
  private var lastAwayRequest = -Double.infinity
  var available = true {
    didSet { if !available { endDrag() } }
  }
  var state: () -> Fields = { [:] }
  var wifiRoute: Fields?
  var keyboardTarget: () -> Fields = { [:] }
  var insertText: ((Message, @escaping () -> Bool, @escaping (String?) -> Void) -> Void)?
  var voice: (Message, UUID, String) -> Fields = { _, _, _ in ["error": "Voice is off on your Mac."]
  }
  // The screen socket returns either an authenticated JPEG or a JSON status.
  var screenFrame: (UUID, String, ScreenQuality, Bool) -> Data = { _, _, _, _ in json(["error": "unavailable"]) }
  var screenFit: (UUID, String, CGSize?) -> Fields = { _, _, _ in ["error": "Display scaling is unavailable."] }
  var screenInputAllowed: (String) -> Bool = { _ in false }
  var screenCursor: (Message) -> Fields? = { _ in nil }
  var screenEnded: (UUID) -> Void = { _ in }
  var voiceEnded: (UUID) -> Void = { _ in }
  var perform: (Message) -> String? = { _ in "Not available." }
  var releaseMouse: () -> Void = {}
  private var drag: (stream: UUID, device: String, screen: Bool, expires: Double)?
  private var dragTimer: Timer?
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
      automaticNearby = saved.automaticNearby ?? true
    } else {
      identity = Curve25519.KeyAgreement.PrivateKey()
      phones = []
      try commit([])
    }
  }
  private func commit(_ list: [Peer], automatic: Bool? = nil) throws {
    let enabled = automatic ?? automaticNearby
    let data = try JSONEncoder().encode(
      Approval(key: identity.rawRepresentation, phones: list, automaticNearby: enabled))
    try data.write(to: path, options: [.atomic])
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
    phones = list
    automaticNearby = enabled
    if let active = sharing, !list.contains(where: { $0.permitsSignIn(active.key) }) {
      sharing = nil
    }
  }
  // Only the Mac can change this policy. Existing devices keep their grants.
  func setAutomaticNearby(_ enabled: Bool) throws {
    guard enabled != automaticNearby else { return }
    refreshRequest()
    try commit(phones, automatic: enabled)
    if enabled, let pending = request, !pending.direct {
      try decide(pending, allow: true)
    }
    change()
  }
  func begin() {
    guard available else { return }
    invite = Invite()
    change()
  }
  func close() {
    invite = nil
    change()
  }
  // Only an explicit request from a visible phone can appear here.
  // A stale request goes away when the phone stops polling. Approved
  // devices have no lease, clock check or last-used cutoff.
  func refreshRequest() {
    if request != nil && now - requestSeen > 15 {
      request = nil
      change()
    }
  }
  func decide(_ item: JoinRequest, allow: Bool) throws {
    refreshRequest()
    guard available, item == request else { return }
    if allow && !phones.contains(where: { $0.owns(item.id) }) {
      guard phones.count < 12 else {
        request = nil
        change()
        return
      }
      try commit(phones + [Peer(id: item.id, name: item.name, added: Date(), pointer: true)])
      invite = nil
    }
    request = nil
    change()
  }
  func edit(_ id: String, alias: String, pointer: Bool) throws {
    var list = phones
    guard let i = list.firstIndex(where: { $0.id == id }) else { return }
    let name = String(alias.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
    list[i].alias = name.isEmpty ? nil : name
    clears[id] = nil
    if let key = list[i].homeKey { clears[key] = nil }
    list[i].pointer = pointer
    if !pointer {
      list[i].screenView = false
      list[i].skydiveMic = false
      list[i].setSignIn(false)
    }
    try commit(list)
    change()
  }
  func allowScreen(_ id: String, enabled: Bool) throws {
    var list = phones
    guard let i = list.firstIndex(where: { $0.id == id }), !enabled || list[i].pointer == true
    else { return }
    list[i].screenView = enabled
    if !enabled { list[i].setSignIn(false) }
    try commit(list)
    change()
  }
  func revoke(_ id: String) throws {
    guard let peer = phones.first(where: { $0.owns(id) }) else { return }
    try commit(phones.filter { $0.id != peer.id })
    for key in [peer.id, peer.homeKey].compactMap({ $0 }) {
      derived[key] = nil
      buckets[key] = nil
      clears[key] = nil
      locks[key] = nil
      lastSeen[key] = nil
    }
    change()
  }
  func resetConnection() {
    endDrag()
    sharing = nil
    clears.removeAll()
    locks.removeAll()
    lastSeen.removeAll()
    request = nil
    close()
  }
  func endDrag(_ stream: UUID? = nil) {
    guard let drag, stream == nil || drag.stream == stream else { return }
    self.drag = nil
    dragTimer?.invalidate()
    dragTimer = nil
    releaseMouse()
  }
  private func dragInput(_ m: Message, _ stream: UUID?, _ phone: Peer) -> String? {
    guard let stream else { return "Trackpad is reconnecting." }
    if m.op == "dragEnd" {
      if drag?.device == phone.id { endDrag(stream) }
      return nil
    }
    if m.op == "dragStart" {
      guard drag == nil else { return "A drag is already in progress." }
      let screen = m.screenCursor == true
      guard !screen || (phone.canViewScreen && screenInputAllowed(phone.id))
      else { return "Open Screen View to drag." }
      if let issue = perform(m) { return issue }
      drag = (stream, phone.id, screen, now + 2.5)
      let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
        guard let self, let drag = self.drag else { timer.invalidate(); return }
        if self.now >= drag.expires || self.consoleLock() == true ||
          !self.phones.contains(where: { $0.id == drag.device && $0.pointer == true }) ||
          (drag.screen && !self.screenInputAllowed(drag.device)) {
          self.endDrag()
        }
      }
      dragTimer = timer
      RunLoop.main.add(timer, forMode: .common)
      return nil
    }
    guard let drag, drag.stream == stream, drag.device == phone.id else { return "The drag ended. Tap twice to try again." }
    guard now < drag.expires, !drag.screen || (phone.canViewScreen && screenInputAllowed(phone.id)) else {
      endDrag(stream)
      return "The drag ended. Tap twice to try again."
    }
    if let issue = perform(m) {
      endDrag(stream)
      return issue
    }
    self.drag?.expires = now + 2.5
    return nil
  }
  func hello(ui: String, includeLAN: Bool = true) -> Data {
    json([
      "key": publicKey, "salt": salt.base64EncodedString(), "clock": now, "v": 1, "ui": ui,
      "name": displayName, "nearby": includeLAN ? nearby : [],
    ])
  }

  // Every command and response has its own direction key, fresh nonce and
  // authenticated request nonce. A fresh salt at each launch separates epochs.
  func handle(
    _ input: Data, stream: Bool = false, voiceID: UUID? = nil, screenID: UUID? = nil, pointerID: UUID? = nil,
    address: String = "", home: String? = nil, install: ((String) -> Void)? = nil, roaming: Bool = false,
    sharingID: UUID? = nil, ui: String? = nil, download: (() -> Data)? = nil, direct: Bool = false,
    deferred: ((Int, Data) -> Void)? = nil
  ) -> (Int, Data)? {
    let tick = now
    guard available else { return (503, Data()) }
    do {
      let wire = try JSONDecoder().decode(Wire.self, from: input)
      guard let raw = Data(base64Encoded: wire.key), raw.count == 32,
        raw.base64EncodedString() == wire.key,
        let packet = Data(base64Encoded: wire.box), packet.count >= 29
      else { return (400, Data()) }
      let approved = phones.contains { $0.owns(wire.key) }
      if (stream || roaming) && !approved { return (403, Data()) }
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
      // A peer can be outside the owner's LAN. Discovery is never a grant.
      if direct && (["prepareInstall", "pair", "openSharing", "uiPackage"].contains(msg.op) ||
        (!approved && !["state", "join", "joinStatus", "cancelJoin"].contains(msg.op))) {
        return (403, Data())
      }
      let nonce = Data(packet.prefix(12))
      if tick >= purgeAt {
        tried = tried.filter { $0.value > tick }
        purgeAt = tick + 1
      }
      let audio = ["voiceStart", "voiceAudio", "voiceEnd"].contains(msg.op)
      let screen = msg.op == "screenFrame" || msg.op == "screenFit"
      let login = msg.op == "openSharing"
      guard stream == (msg.pointer || audio || screen || login),
        login == (sharingID != nil), audio == (voiceID != nil),
        screen == (screenID != nil)
      else {
        return (400, Data())
      }
      // The owning voice session can acknowledge a late audio frame without
      // playing it. Input commands still expire at 450 ms.
      let skew = screen ? 2.5 : audio ? 1.5 : stream ? 0.45 : 6.0
      guard abs(tick - msg.t) <= skew, tried[raw + nonce] == nil else { return (409, Data()) }
      tried[raw + nonce] = tick + 2 * skew + 0.1
      if let sharingID {
        guard approved, sharing == nil, tick - lastSharing >= 3,
              phones.contains(where: { $0.permitsSignIn(wire.key) }),
              consoleLock() == true else { return (403, Data()) }
        lastSharing = tick
        sharing = SignInConnection(stream: sharingID, key: wire.key, now: tick)
        // Account selection stays on the Mac. Only a live, authenticated
        // sign-in request receives it, never discovery or ordinary polling.
        #if AIRCONTROL_TEST
          let account = "test-user"
        #else
          let account = NSUserName()
        #endif
        let sealed = try ChaChaPoly.seal(json(["ok": true, "account": account, "signInID": sharingID.uuidString]),
          using: keys.reply, authenticating: nonce)
        return (200, sealed.combined)
      }
      // Only the paired, encrypted request path can carry a build when the
      // installation URL is asleep but the other HTTPS route is connected.
      if msg.op == "uiPackage" {
        guard approved, let ui, msg.target == ui, let download else { return (403, Data()) }
        if let last = lastDownload[wire.key], tick - last < 2 { return (429, Data()) }
        lastDownload = lastDownload.filter { tick - $0.value < 2 }
        lastDownload[wire.key] = tick
        let sealed = try ChaChaPoly.seal(download(), using: keys.reply, authenticating: nonce)
        return (200, sealed.combined)
      }
      if let screenID {
        guard let phone = phones.first(where: { $0.owns(wire.key) }),
          phone.canViewScreen
        else { return (403, Data()) }
        lastSeen[phone.id] = tick
        let quality: ScreenQuality = msg.screenPreview == true ? .voice
          : msg.screenAway == true ? .away : .normal
        let frame: Data
        if msg.op == "screenFit" {
          if msg.value == 0 {
            frame = json(screenFit(screenID, phone.id, nil))
          } else if msg.value == 1, let w = msg.x, let h = msg.y,
            (240...4096).contains(w), (160...4096).contains(h) {
            frame = json(screenFit(screenID, phone.id, CGSize(width: Double(w), height: Double(h))))
          } else {
            frame = json(["error": "Viewer size is unavailable."])
          }
        } else {
          frame = screenFrame(screenID, phone.id, quality, msg.screenCursor == true)
        }
        let sealed = try ChaChaPoly.seal(frame, using: keys.reply, authenticating: nonce)
        return (200, sealed.combined)
      }
      let reply: Fields
      if let voiceID {
        guard let phone = phones.first(where: { $0.owns(wire.key) }), phone.pointer == true else {
          return (403, Data())
        }
        lastSeen[phone.id] = now
        reply = voice(msg, voiceID, wire.key)
      } else {
        // The editor processes text events asynchronously. Hold only this HTTP
        // response while it catches up, leaving the main queue free for input.
        var finishText: ((String?) -> Void)?
        if ["type", "screenText"].contains(msg.op), msg.text != nil, let deferred {
          finishText = { issue in
            let fields: Fields = issue.map { ["error": $0] } ?? ["ok": true]
            do {
              let sealed = try ChaChaPoly.seal(json(fields), using: keys.reply, authenticating: nonce)
              deferred(200, sealed.combined)
            } catch { deferred(400, Data()) }
          }
        }
        guard var result = route(
          msg, wire.key, address: address, home: home, install: install, direct: direct,
          pointerID: pointerID, finishText: finishText)
        else { return nil }
        if result["name"] != nil, let ui { result["ui"] = ui }
        if direct {
          result["unlock"] = false
          result.removeValue(forKey: "nearby")
        }
        reply = result
      }
      let sealed = try ChaChaPoly.seal(json(reply), using: keys.reply, authenticating: nonce)
      return (200, sealed.combined)
    } catch { return (400, Data()) }
  }
  private func route(
    _ m: Message, _ id: String, address: String, home: String?,
    install: ((String) -> Void)?, direct: Bool, pointerID: UUID?, finishText: ((String?) -> Void)?
  ) -> Fields? {
    let address = direct ? "Nearby · " + SHA256.hash(data: Data((publicKey + id).utf8))
      .prefix(3).map { String(format: "%02X", $0) }.joined() : address
    let label: String = ["iPhone", "iPad", "Mac"].first { $0 == (m.device ?? "") } ?? "Browser"
    let known = phones.contains { $0.owns(id) }
    if m.op == "nearby" { return ["nearby": nearby, "saved": known] }
    // A newly discovered phone cannot join at a locked console. Saved
    // devices can still reconnect as usual even if the address changed.
    if !known && ["join", "pair", "prepareInstall"].contains(m.op) && consoleLock() == true {
      return ["error": "locked"]
    }
    if !known && (m.op == "join" || m.op == "joinStatus" || m.op == "cancelJoin") {
      refreshRequest()
      if request?.id == id && request?.address == address && request?.direct == direct {
        if m.op == "cancelJoin" {
          request = nil
          change()
          return ["ok": true]
        }
        requestSeen = now
        return ["waiting": true, "address": address]
      }
      guard m.op == "join" else { return ["error": "declined"] }
      guard request == nil else { return ["error": "pending"] }
      guard phones.count < 12 else { return ["error": "limit"] }
      // The listener validated the subnet or Tailscale owner. A
      // discovery advertisement, status poll or unknown command never enrolls.
      if !direct && automaticNearby && !address.isEmpty {
        do {
          try commit(phones + [Peer(id: id, name: label, added: Date(), pointer: true)])
        } catch { return ["error": "storage"] }
        close()
        return ["ok": true, "name": displayName]
      }
      request = JoinRequest(id: id, name: label, address: address, direct: direct)
      requestSeen = now
      change()
      return ["waiting": true, "address": address]
    }

    if m.op == "pair" && m.confirmation == "home" {
      guard let install else { return ["error": "unpaired"] }
      if !known {
        guard let home, home.utf8.count == 32 else { return ["error": "unpaired"] }
        let digest = Data(SHA256.hash(data: Data(home.utf8)))
        var saved = phones
        guard let i = saved.firstIndex(where: { $0.installDigest == digest && $0.homeKey == nil })
        else { return ["error": "unpaired"] }
        saved[i].unlockKey = nil
        saved[i].homeKey = id
        saved[i].installDigest = nil
        do { try commit(saved) } catch { return ["error": "storage"] }
        if request?.id == id { request = nil }
        change()
      }
      install("")
    } else if m.op == "pair" || m.op == "prepareInstall" {
      let staging = m.op == "prepareInstall"
      guard !staging || install != nil else { return ["error": "unpaired"] }
      var saved = phones
      if !known {
        guard let invite, invite.ticket == m.proof else { return ["error": "unpaired"] }
        guard saved.count < 12 else { return ["error": "limit"] }
        saved.append(Peer(id: id, name: label, added: Date(), pointer: true))
      }
      // A single HTTPS installation ticket survives Mac restarts. The Mac
      // keeps only its digest. Never place the phone's private key in a cookie.
      var token: String?
      if staging, let i = saved.firstIndex(where: { $0.id == id }), saved[i].homeKey == nil {
        let previous = home.map { Data(SHA256.hash(data: Data($0.utf8))) }
        if previous == nil || saved[i].installDigest != previous {
          let value = Invite.token()
          saved[i].installDigest = Data(SHA256.hash(data: Data(value.utf8)))
          token = value
        }
      }
      if saved != phones {
        do { try commit(saved) } catch { return ["error": "storage"] }
      }
      if let token { install?(token) }
      if !known {
        if request?.id == id { request = nil }
        close()
      }
    }
    guard let phone = phones.first(where: { $0.owns(id) }) else { return ["error": "unpaired"] }
    lastSeen[phone.id] = now
    if ["join", "joinStatus", "cancelJoin", "prepareInstall"].contains(m.op) {
      return ["ok": true, "name": displayName]
    }
    if m.op == "openAway" {
      // A paired phone can show setup, never authorize a network or open a supplied URL.
      guard phone.pointer == true else { return ["error": "pointer"] }
      if now - lastAwayRequest > 8 {
        lastAwayRequest = now
        openAway()
      }
      return ["ok": true]
    }
    if m.op == "screenText" {
      guard phone.canViewScreen, screenInputAllowed(phone.id), m.text != nil, m.special == nil,
        let insertText, let finishText
      else { return ["error": "Open Screen View to send text."] }
      insertText(m, { [weak self] in
        guard let self, self.available, self.screenInputAllowed(phone.id) else { return false }
        return self.phones.contains { $0.owns(id) && $0.canViewScreen }
      }, finishText)
      return nil
    }
    if m.op == "keyboardTarget" || m.op == "type" {
      guard phone.pointer == true else {
        return ["error": "Enable mouse and keyboard for this iPhone on your Mac."]
      }
      if m.op == "keyboardTarget" { return keyboardTarget() }
      let pending = clears.removeValue(forKey: id)
      if m.text != nil {
        guard m.special == nil, let insertText, let finishText else {
          return ["error": "Text input unavailable."]
        }
        // Sending a long draft can span several turns of the main run loop.
        // A user can revoke access or pause the remote between packets.
        insertText(m, { [weak self] in
          guard let self, self.available else { return false }
          return self.phones.contains { $0.owns(id) && $0.pointer == true }
        }, finishText)
        return nil
      }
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
      if m.op == "screenKey" || (m.op == "swipe" && m.screenCursor == true),
        !phone.canViewScreen || !screenInputAllowed(phone.id) {
        return ["error": "Open Screen View to send keys."]
      }
      if m.drag {
        if let error = dragInput(m, pointerID, phone) { return ["error": error] }
      } else if m.op != "probe" {
        if drag != nil && m.op != "screenKey" { return ["error": "A drag is already in progress."] }
        if let error = perform(m) { return ["error": error] }
      }
      var reply: Fields = ["ok": true]
      if m.screenCursor == true, phone.canViewScreen, screenInputAllowed(phone.id) {
        reply["cursor"] = screenCursor(m)
      }
      return reply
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
    // Sample after reading the controls. A phone's first HTTPS request can
    // spend seconds waking its VPN before the Mac sees any traffic.
    if m.op == "state" || m.op == "pair" {
      if m.op == "state" {
        result["clock"] = now
        if !direct, let active = sharing, active.key == id, active.stream.uuidString == m.signInID,
          sharingPhase(active.stream, foreground: true) != .ended {
          result["signInID"] = active.stream.uuidString
        }
      }
      if let stamp = m.wifiStamp, let wifiRoute, stamp != wifiRoute["stamp"] as? String {
        result["wifiRoute"] = wifiRoute
      }
    }
    result["pointer"] = phone.pointer == true
    result["skydiveAllowed"] = phone.canUseSkydive
    result["screenView"] = phone.canViewScreen
    result["unlock"] = phone.permitsSignIn(id)
    result["deviceTag"] = phone.deviceTag
    result["device"] = phone.displayName
    if let e = error { result["error"] = e }
    return result
  }
}
