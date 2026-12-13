import AudioToolbox
import Cocoa
import CoreImage.CIFilterBuiltins
import Network
import SwiftUI

final class AppModel: ObservableObject {
  static let port: UInt16 = 8427
  let session: Pairing
  let away = Away()
  @Published var showAway = false
  // Keep the QR and its label in sync as Away starts or stops. A stable
  // Tailscale origin survives a new DHCP lease, even without a cached shell.
  @Published private(set) var awayInstallURL: String?
  @Published var preferAwayQR = true {
    didSet { if oldValue != preferAwayQR { refresh() } }
  }
  var usingAwayQR: Bool { preferAwayQR && awayInstallURL != nil && !setupOpen }
  var openWindow: () -> Void = {}
  func chooseAway(_ mode: Away.Mode) {
    away.select(mode)
    startAway()
  }
  private func startAway() {
    guard running, !paused else { return }
    away.startIfNeeded(session: session, web: web, support: support)
  }
  private let controls = Controls()
  private let screen = ScreenView()
  @Published private(set) var sharingWith: String?
  @Published var needsScreenAccess = false
  private var server: LocalServer?
  private var timer: Timer?
  private var opened = false
  private var imageTicket: String?
  private var ticks = 0
  private var retryLAN = Date.distantPast
  private var retryVoice = Date.distantPast
  private var previousOrigins = Set<String>()
  private var wakeObserver: NSObjectProtocol?
  private var httpsFailures = 0
  var didChange: (() -> Void)?
  @Published var running = false
  @Published var paused = UserDefaults.standard.bool(forKey: "paused")
  @Published var permission = false
  @Published var issue: String?
  @Published var qr: NSImage?
  @Published var request: JoinRequest?
  @Published private(set) var automaticNearby: Bool
  @Published var phones: [Peer] = []
  @Published var active: Set<String> = []
  @Published var awake = 0
  @Published var picture = true
  @Published var copied = false
  @Published var failure = false
  var local: LAN? { server?.lan }
  var address: String { (local?.ip ?? "") + ":\(Self.port)" }
  var stableAddress: String { (local?.host ?? "") + ":\(Self.port)" }
  var accessURL: String { "http://" + stableAddress }
  private let support: URL
  private var voiceServer: LocalServer?
  private var voiceBridge: VoiceBridge?
  private var setupOpen = false
  private var publicCertificate: Data?
  @Published var voiceStatus = ""
  @Published var fingerprint = ""
  @Published private var localVoiceReady = false
  @Published private(set) var automaticHost: String?
  @Published private(set) var automaticBusy = false
  @Published private(set) var automaticStatus = ""
  private var automaticServer: LocalServer?
  private var automaticDigest: Data?
  private var automaticGeneration = UUID()
  private var automaticCheck = Date.distantFuture
  private let certificateQueue = DispatchQueue(label: "AirControl.HTTPS", qos: .utility)
  var voiceReady: Bool { localVoiceReady || automaticHost != nil }
  var automatic: AutomaticHTTPS? { local.map { AutomaticHTTPS(support: support, ip: $0.ip) } }
  @Published var speaking = false
  @Published var voiceStarting = false
  var voiceURL: String {
    if let automaticHost { return "https://\(automaticHost):\(AutomaticHTTPS.port)" }
    return "https://" + (local?.host ?? "") + ":8428"
  }
  var voiceWanted: Bool { UserDefaults.standard.bool(forKey: "voiceEnabled") }

  func voiceSetup(_ show: Bool) {
    setupOpen = show
    if show {
      if voiceReady { voicePair() }
    } else {
      session.close()
      if opened && (picture || phones.isEmpty) { newInvite() }
    }
  }
  func voicePair() {
    guard setupOpen, voiceReady, opened, running, !paused else { return }
    session.begin()
  }
  private func closeVoice() {
    automaticGeneration = UUID()
    automaticCheck = .distantFuture
    previousOrigins.removeAll()
    httpsFailures = 0
    automaticServer?.stop()
    automaticServer = nil
    automaticHost = nil
    automaticDigest = nil
    automaticStatus = ""
    automaticBusy = false
    closeLocalVoice()
    voiceBridge?.stop()
    voiceBridge = nil
  }
  private func closeLocalVoice() {
    voiceServer?.stop()
    voiceServer = nil
    localVoiceReady = false
    voiceStarting = false
    publicCertificate = nil
    server?.setupCertificate = nil
    server?.voiceCertificateName = nil
    fingerprint = ""
    voiceStatus = ""
  }
  func disableVoice() {
    do { try automatic?.disable() } catch {
      automaticStatus = "Couldn’t save this change. Try again."
      return
    }
    UserDefaults.standard.set(false, forKey: "voiceEnabled")
    closeVoice()
    session.close()
  }
  @available(macOS 15.0, *)
  private func ensureBridge() throws {
    guard voiceBridge == nil else { return }
    let mic = try PhoneMicrophone()
    let bridge = VoiceBridge(mic, provider: WisprFlow())
    mic.onFailure = { [weak bridge] in bridge?.stop() }
    bridge.change = { [weak self] value in self?.speaking = value }
    bridge.interruptionAlert = { AudioServicesPlayAlertSound(kSystemSoundID_UserPreferredAlert) }
    voiceBridge = bridge
  }

  // Explicit Mac consent also covers later leases on this same home network.
  func enableAutomatic() {
    guard #available(macOS 15.0, *), let automatic, running, !paused else {
      automaticStatus = "Voice needs macOS 15 and a private Wi-Fi network."
      return
    }
    do {
      try automatic.enable(fingerprint: local.flatMap(AutomaticHTTPS.fingerprint))
      prepareAutomatic()
    } catch { automaticStatus = "Couldn’t save your setup. Try again." }
  }

  private func recoverHTTPS() {
    guard !automaticBusy, running, !paused, let lan = local, let automatic else { return }
    if automatic.approved {
      prepareAutomatic(renew: automaticHost != nil)
      return
    }
    automaticCheck = Date().addingTimeInterval(30)
    let fingerprint = AutomaticHTTPS.fingerprint(lan)
    guard automatic.canRecover(lan, fingerprint: fingerprint) else {
      automaticStatus = "Enable Voice to use this network, or connect with Away."
      return
    }
    do {
      try automatic.enable(fingerprint: fingerprint)
      prepareAutomatic()
    } catch {
      automaticStatus = "Couldn’t restore HTTPS. Retrying…"
    }
  }

  private func retryHTTPS() {
    httpsFailures += 1
    automaticCheck = Date().addingTimeInterval(min(300, 6 * pow(2, Double(min(6, httpsFailures - 1)))))
  }

  private func prepareAutomatic(renew: Bool = false) {
    guard #available(macOS 15.0, *), !automaticBusy, running, !paused, let lan = local,
      let automatic, automatic.approved
    else { return }
    automaticBusy = true
    automaticStatus = ""
    let generation = automaticGeneration
    certificateQueue.async { [weak self] in
      let result = Result { try automatic.prepare(renew: renew) }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.automaticGeneration == generation, self.local == lan, self.running
        else { return }
        self.automaticBusy = false
        do {
          let cert = try result.get()
          self.automaticCheck = Date().addingTimeInterval(renew ? 43200 : 300)
          if self.automaticDigest == cert.digest {
            self.httpsFailures = 0
            return
          }
          if self.automaticHost != nil && (self.speaking || self.sharingWith != nil) {
            self.automaticCheck = Date().addingTimeInterval(60)
            return
          }
          try self.ensureBridge()
          let endpoint = try LocalServer(
            lan: lan, port: AutomaticHTTPS.port, web: self.web,
            engine: self.session, identity: cert.identity, automaticHost: cert.host,
            certificates: cert.certificates)
          endpoint.roamingOrigins = { [weak self] in
            guard let self, let name = self.away.host else { return [] }
            return self.previousOrigins.union(["https://\(name):8430"])
          }
          self.automaticServer?.stop()
          self.automaticServer = endpoint
          self.automaticBusy = true
          endpoint.start { [weak self, weak endpoint] issue in
            guard let self, let endpoint, self.automaticServer === endpoint else { return }
            self.automaticBusy = false
            if let issue {
              self.automaticServer = nil
              self.automaticHost = nil
              self.automaticDigest = nil
              endpoint.stop()
              self.automaticStatus = issue
              self.retryHTTPS()
            } else {
              self.httpsFailures = 0
              self.automaticDigest = cert.digest
              self.automaticHost = cert.host
              if self.setupOpen { self.voicePair() }
            }
            self.refresh()
          }
        } catch {
          self.automaticStatus =
            (error as? AutomaticHTTPS.Failure)?.errorDescription
            ?? "Couldn’t start secure Voice. Check Wi-Fi and try again."
          self.retryHTTPS()
        }
      }
    }
  }

  func stopSpeaking() { voiceBridge?.stop() }
  func enableVoice(renew: Bool = false) {
    guard !voiceStarting, !localVoiceReady, let lan = local, running else { return }
    guard #available(macOS 15.0, *) else {
      voiceStatus = "Voice needs macOS 15 or later."
      return
    }
    voiceStarting = true
    retryVoice = Date().addingTimeInterval(30)
    voiceStatus = "Preparing the secure address…"
    let folder = support
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result { try VoiceIdentity(host: lan.host, folder: folder, renew: renew) }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.voiceStarting, self.local == lan, self.running else { return }
        do {
          let cert = try result.get()
          let endpoint = try LocalServer(
            lan: lan, port: 8428, web: self.web, engine: self.session, identity: cert.identity)
          try self.ensureBridge()
          self.voiceServer = endpoint
          self.publicCertificate = cert.certificate
          self.fingerprint = cert.fingerprint
          endpoint.start { [weak self, weak endpoint] issue in
            guard let self, let endpoint, self.voiceServer === endpoint else { return }
            self.voiceStarting = false
            if let issue {
              self.closeLocalVoice()
              self.voiceStatus = issue
            } else {
              UserDefaults.standard.set(true, forKey: "voiceEnabled")
              self.server?.voiceCertificateName = cert.name
              self.localVoiceReady = true
              self.voiceStatus = "AirControl Mic (Virtual)"
              if self.setupOpen { self.voicePair() } else { self.refresh() }
            }
          }
        } catch {
          self.closeLocalVoice()
          self.voiceStatus = error.localizedDescription
        }
      }
    }
  }
  // This check can only be initiated from the local Mac setup sheet. Use the
  // same reader check, Fn press/release and audio pacing as a paired phone.
  @MainActor func testVoice(_ audio: Data, validate: @escaping () -> Bool) async throws -> String? {
    guard voiceReady, let bridge = voiceBridge, audio.count % VoicePCM.byteCount == 0 else {
      return "Enable Voice before testing."
    }
    let id = UUID()
    let phone = "local-sample"
    let answer = bridge.start(id: id, phone: phone) { [weak self] in
      guard let self, self.permission, self.setupOpen else { return false }
      return validate()
    }
    if let error = answer["error"] as? String { return error }
    defer { bridge.disconnect(id) }
    var offset = 0
    var ready = false
    var deadline = bridge.now
    while offset < audio.count {
      try Task.checkCancellation()
      let packet =
        ready
        ? audio.subdata(in: offset..<(offset + VoicePCM.byteCount))
        : Data(count: VoicePCM.byteCount)
      let result = bridge.handle(
        Message(t: bridge.now, op: "voiceAudio", audio: packet.base64EncodedString()), id: id,
        phone: phone)
      if let issue = result["error"] as? String { return issue }
      if ready { offset += VoicePCM.byteCount }
      ready = result["listening"] as? Bool == true
      deadline = max(deadline + VoicePCM.duration, bridge.now)
      let delay = deadline - bridge.now
      if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
    }
    return nil
  }
  private func voice(_ message: Message, _ stream: UUID, _ phone: String) -> Fields {
    guard let bridge = voiceBridge, voiceReady, running, !paused else {
      return ["error": "Enable Voice on the Mac first."]
    }
    if message.op == "voiceStart" {
      guard let check = controls.voiceFocus(message.target) else {
        return ["error": "Click a normal text field on your Mac, then tap the mic again."]
      }
      return bridge.start(id: stream, phone: phone, manual: message.confirmation == "manualInput") {
        [weak self] in
        guard let self,
          self.session.phones.contains(where: { $0.owns(phone) && $0.pointer == true })
        else { return false }
        return check()
      }
    }
    return bridge.handle(message, id: stream, phone: phone)
  }

  private let web: URL
  init() throws {
    let root = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    support = root.appendingPathComponent("AirControl", isDirectory: true)
    session = try Pairing(folder: support)
    automaticNearby = session.automaticNearby
    session.computerName = Host.current().localizedName ?? "Mac"
    guard let website = Bundle.main.resourceURL?.appendingPathComponent("Site") else {
      throw CocoaError(.fileNoSuchFile)
    }
    web = website
    session.openAway = { [weak self] in
      guard let self, !self.controls.locked else { return }
      self.openWindow()
      self.showAway = true
    }
    away.origins = { [weak self] in
      guard let self else { return [] }
      var origins = self.previousOrigins
      if let name = self.automaticHost { origins.insert("https://\(name):8429") }
      if self.localVoiceReady, let local = self.local { origins.insert("https://\(local.host):8428") }
      return origins
    }
    session.state = { [weak self] in
      guard let self else { return [:] }
      var result = self.controls.state()
      result["name"] = self.session.displayName
      result["awayHost"] = self.away.host
      if self.away.host != nil { result["homeHost"] = self.automaticHost }
      result["awayState"] = self.away.mode == .off ? "off"
        : self.away.login != nil ? "login" : self.away.failed ? "error"
        : self.away.host != nil ? "ready" : "starting"
      result["voiceEnabled"] = self.voiceReady
      if self.voiceReady, let bridge = self.voiceBridge {
        result["flowRunning"] = bridge.running
        result["voiceHost"] = self.automaticHost ?? self.local?.host
      }
      return result
    }
    screen.allowed = { [weak self] device in
      guard let self, self.running, !self.paused, self.controls.permission, !self.controls.locked
      else { return false }
      return self.session.phones.contains {
        $0.id == device && $0.canViewScreen
      }
    }
    screen.changed = { [weak self] device in
      self?.sharingWith = device
      self?.didChange?()
    }
    session.screenFrame = { [weak self] id, device in
      self?.screen.read(id, device) ?? json(["error": "unavailable"])
    }
    session.screenEnded = { [weak self] id in self?.screen.end(id) }
    session.voice = { [weak self] message, stream, phone in
      self?.voice(message, stream, phone) ?? ["error": "Voice off"]
    }
    session.voiceEnded = { [weak self] stream in self?.voiceBridge?.disconnect(stream) }
    session.keyboardTarget = { [weak self] in self?.controls.keyboardTarget() ?? [:] }
    session.perform = { [weak self] m in self?.controls.run(m) }
    session.change = { [weak self] in self?.refresh() }
    phones = session.phones
    permission = controls.permission
    picture = phones.isEmpty
  }
  func start() {
    network()
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.network(force: true) }
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.ticks += 1
      self.session.refreshRequest()
      if self.ticks % 3 == 0 {
        self.network()
        self.startAway()
        if self.running && self.voiceWanted && !self.localVoiceReady && !self.voiceStarting
          && Date() >= self.retryVoice {
          self.enableVoice()
        }
      }
      if self.ticks % 3 == 0, Date() >= self.automaticCheck, !self.speaking,
        self.sharingWith == nil
      {
        self.recoverHTTPS()
      }
      self.controls.tick()
      if self.opened || self.ticks % 3 == 0 { self.refresh() }
    }
  }
  func stop() {
    timer?.invalidate()
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    away.stop()
    screen.stop()
    closeVoice()
    server?.stop()
    controls.endAwake()
  }
  func show() {
    opened = true
    refresh()
    if phones.isEmpty && session.invite == nil { newInvite() }
  }
  func hide() {
    opened = false
    session.close()
    picture = phones.isEmpty
  }
  func newInvite() {
    picture = true
    if running && !paused && opened { session.begin() }
  }
  func devices() {
    picture = false
    session.close()
  }
  func setAutomaticNearby(_ value: Bool) {
    do { try session.setAutomaticNearby(value) } catch { failure = true }
    automaticNearby = session.automaticNearby
  }
  func decide(_ item: JoinRequest, allow: Bool) {
    do { try session.decide(item, allow: allow) } catch { failure = true }
  }
  func edit(_ phone: Peer, alias: String, pointer: Bool) {
    do { try session.edit(phone.id, alias: alias, pointer: pointer) } catch { failure = true }
  }
  func requestScreenPermission() {
    needsScreenAccess = !ScreenView.authorize()
  }
  func allowScreen(_ phone: Peer, _ enabled: Bool) {
    if enabled && !ScreenView.authorize() {
      needsScreenAccess = true
      return
    }
    do { try session.allowScreen(phone.id, enabled: enabled) } catch { failure = true }
  }
  func stopSharing() {
    if let id = sharingWith, let phone = phones.first(where: { $0.id == id }) {
      allowScreen(phone, false)
    }
    screen.stop()
  }
  func forget(_ phone: Peer) {
    do { try session.revoke(phone.id) } catch { failure = true }
  }
  func setPaused(_ value: Bool) {
    paused = value
    UserDefaults.standard.set(value, forKey: "paused")
    if value { controls.endAwake() }
    network(force: true)
  }
  func endTimer() {
    controls.endAwake()
    refresh()
  }
  func copyAddress() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("http://" + address, forType: .string)
    copied = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { [weak self] in self?.copied = false }
  }
  func network(force: Bool = false) {
    let lan = paused ? nil : LAN.current()
    if !force, local == lan, (paused || issue != nil && lan == nil || running || Date() < retryLAN) {
      return
    }
    retryLAN = Date().addingTimeInterval(9)
    away.stop()
    screen.stop()
    closeVoice()
    server?.stop()
    server = nil
    running = false
    session.available = false
    controls.playback.reset()
    session.resetConnection()
    issue = nil
    if paused { return }
    guard let lan else {
      issue = "Join a private Wi-Fi or Ethernet network. AirControl needs a local IPv4 address."
      return
    }
    do {
      let created = try LocalServer(lan: lan, port: Self.port, web: web, engine: session)
      server = created
      created.start { [weak self, weak created] problem in
        guard let self, let created, self.server === created else { return }
        self.running = problem == nil
        self.issue = problem
        self.session.available = self.running
        if self.running {
          self.previousOrigins = self.automatic?.savedOrigins() ?? []
          self.startAway()
          if self.voiceWanted { self.enableVoice() }
          if self.automatic?.approved == true {
            self.prepareAutomatic()
          } else if self.automatic?.changedAddress == true {
            self.automaticStatus = "Wi-Fi address changed. Checking your saved network…"
            self.automaticCheck = Date().addingTimeInterval(6)
          }
        }
        if !self.running { self.away.stop() }
        if self.running && self.picture && self.opened { self.newInvite() } else { self.refresh() }
      }
    } catch { issue = error.localizedDescription }
  }
  private func refresh() {
    let allowed = controls.permission
    if allowed != permission { permission = allowed }
    if awake != controls.awake { awake = controls.awake }
    if let viewer = screen.phone, !screen.allowed(viewer) { screen.stop() }
    if phones != session.phones {
      if phones.count < session.phones.count { picture = false }
      phones = session.phones
    }
    let online = Set(session.lastSeen.compactMap { session.now - $0.value < 10 ? $0.key : nil })
    if active != online { active = online }
    if request != session.request { request = session.request }
    // Offer only the public certificate while the fingerprint is on the Mac.
    server?.setupCertificate =
      localVoiceReady && automaticHost == nil && opened
        && (setupOpen || (picture && session.invite != nil))
      ? publicCertificate : nil
    if awayInstallURL != away.address { awayInstallURL = away.address }
    if let invite = session.invite {
      let start: String
      if usingAwayQR, let awayInstallURL {
        start = awayInstallURL + "#install."
      } else if automaticHost != nil {
        start = voiceURL + "/#install."
      } else {
        start = accessURL + (localVoiceReady ? "/#voice." : "/#v1.")
      }
      let link = start + session.advertisedKey + "." + invite.ticket
      if link != imageTicket {
        imageTicket = link
        qr = Self.qrCode(link)
      }
    } else if imageTicket != nil {
      qr = nil
      imageTicket = nil
    }
    didChange?()
  }
  static func qrCode(_ text: String) -> NSImage? {
    let generator = CIFilter.qrCodeGenerator()
    generator.message = Data(text.utf8)
    generator.correctionLevel = "M"
    guard let ci = generator.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)),
      let cg = CIContext().createCGImage(ci, from: ci.extent)
    else { return nil }
    return NSImage(cgImage: cg, size: ci.extent.size)
  }
}
