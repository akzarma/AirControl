import AudioToolbox
import Cocoa
import CoreImage.CIFilterBuiltins
import Network
import LocalAuthentication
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
  var usingAwayQR: Bool {
    awayInstallURL != nil && (!lanRunning || (setupOpen ? privateVoiceReady : preferAwayQR))
  }
  var waitingForAwayQR: Bool {
    !setupOpen && preferAwayQR && away.mode != .off && awayInstallURL == nil
  }
  var openWindow: () -> Void = {}
  func chooseAway(_ mode: Away.Mode) {
    objectWillChange.send()
    away.select(mode)
    preferAwayQR = true
    startAway()
    refresh()
  }
  private func startAway() {
    guard !paused else { return }
    away.startIfNeeded(session: session, web: web, support: support)
  }
  private let controls = Controls()
  private let screen = ScreenView()
  @Published private(set) var sharingWith: String?
  @Published private(set) var signingIn = false
  @Published var needsScreenAccess = false
  private var server: LocalServer?
  private let wifi = WiFiRoute()
  private let paths = NWPathMonitor()
  private lazy var nearby = NearbyHost(session)
  @Published private(set) var nearbyReady = false
  @Published var nearbyEnabled = !UserDefaults.standard.bool(forKey: "nearbyOff") {
    didSet {
      UserDefaults.standard.set(!nearbyEnabled, forKey: "nearbyOff")
      if nearbyEnabled && !paused { nearby.start() } else { nearby.stop() }
    }
  }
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
  @Published private(set) var lanRunning = false
  var running: Bool { !paused && (lanRunning || awayInstallURL != nil || nearbyReady) }
  var directOnly: Bool { nearbyReady && !lanRunning && awayInstallURL == nil }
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
  @Published private var voiceBridge: VoiceBridge?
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
  var lanVoiceReady: Bool { localVoiceReady || automaticHost != nil }
  private var privateVoiceReady: Bool { awayInstallURL != nil && voiceBridge != nil }
  var voiceReady: Bool { lanVoiceReady || privateVoiceReady }
  var automatic: AutomaticHTTPS? { local.map { AutomaticHTTPS(support: support, ip: $0.ip) } }
  @Published var speaking = false
  @Published var voiceStarting = false
  var voiceURL: String {
    if setupOpen, usingAwayQR, let awayInstallURL { return awayInstallURL }
    if let automaticHost { return "https://\(automaticHost):\(AutomaticHTTPS.port)" }
    return "https://" + (local?.host ?? "") + ":8428"
  }
  var voiceWanted: Bool { UserDefaults.standard.bool(forKey: "voiceEnabled") }
  private var privateVoiceWanted: Bool {
    voiceWanted || !previousOrigins.isEmpty || UserDefaults.standard.bool(forKey: "privateVoiceEnabled")
  }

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
    guard setupOpen, voiceReady, opened, running else { return }
    if session.invite == nil { session.begin() } else { refresh() }
  }
  // Changing interfaces invalidates LAN listeners and in-flight certificate
  // callbacks. Each closed stream releases only its own audio or screen feed.
  private func closeLANVoice() {
    automaticGeneration = UUID()
    automaticCheck = .distantFuture
    httpsFailures = 0
    automaticServer?.stop()
    automaticServer = nil
    automaticHost = nil
    automaticDigest = nil
    automaticStatus = ""
    automaticBusy = false
    closeLocalVoice()
  }
  private func closeBridge() {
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
    do { try AutomaticHTTPS.disable(support: support) } catch {
      automaticStatus = "Couldn’t save this change. Try again."
      return
    }
    UserDefaults.standard.set(false, forKey: "voiceEnabled")
    UserDefaults.standard.set(false, forKey: "privateVoiceEnabled")
    previousOrigins.removeAll()
    closeLANVoice()
    closeBridge()
    session.close()
  }
  func enablePrivateVoice() {
    guard #available(macOS 15.0, *), awayInstallURL != nil, !paused else {
      voiceStatus = "Voice needs macOS 15 and an active Tailscale connection."
      return
    }
    ensureBridge()
    UserDefaults.standard.set(true, forKey: "privateVoiceEnabled")
    voiceStatus = ""
    voicePair()
  }
  @available(macOS 15.0, *)
  private func ensureBridge() {
    guard voiceBridge == nil else { return }
    let mic = RecoverableFlowMic()
    let bridge = VoiceBridge(mic, provider: WisprFlow(), skydive: SkydiveInput(SkydiveAudio.route))
    mic.onFailure = { [weak bridge] in
      if bridge?.usingSkydive == false { bridge?.stop() }
    }
    bridge.change = { [weak self] value in self?.speaking = value }
    bridge.interruptionAlert = { AudioServicesPlayAlertSound(kSystemSoundID_UserPreferredAlert) }
    voiceBridge = bridge
    // Make the input available in the Flow menu when possible. A Flow
    // device error leaves the transport and Skydive usable.
    _ = try? mic.prepare()
  }

  // Opting in applies to future private LAN addresses on this Mac. The
  // per-network default still only follows leases on the recognized router.
  func followNetworks(_ enabled: Bool) {
    guard let automatic else { return }
    do {
      try automatic.followNetworks(enabled)
      objectWillChange.send()
    } catch { automaticStatus = "Couldn’t save this setting. Try again." }
  }

  func enableAutomatic() {
    guard #available(macOS 15.0, *), let automatic, lanRunning, !paused else {
      automaticStatus = "Voice needs macOS 15 and a private Wi-Fi network."
      return
    }
    do {
      try automatic.enable(fingerprint: local.flatMap(AutomaticHTTPS.fingerprint))
      prepareAutomatic()
    } catch { automaticStatus = "Couldn’t save your setup. Try again." }
  }

  private func recoverHTTPS() {
    guard !automaticBusy, lanRunning, !paused, let lan = local, let automatic else { return }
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

  // Only installed origins from this Mac can try a different listener.
  // Pairing also checks the saved device key for every roaming request.
  private var trustedOrigins: Set<String> {
    var origins = previousOrigins
    if let name = away.wifiClientHost { origins.insert("https://\(name):8430") }
    if localVoiceReady, let name = local?.host, LocalServer.validHost(name) {
      origins.insert("https://\(name):8428")
    }
    return origins
  }

  // An installed private-origin PWA can still run from its cache on a
  // LAN after Away has been switched off. This list applies only to the
  // local, paired-only transport and never starts or authenticates a VPN.
  private var wifiOrigins: Set<String> {
    var result = trustedOrigins
    if let host = local?.host, LocalServer.validHost(host) {
      result.insert("https://\(host):8428")
    }
    if let host = UserDefaults.standard.string(forKey: "aircontrol.wifi.savedOrigin"),
      LocalServer.validAwayHost(host) { result.insert("https://\(host):8430") }
    return result
  }

  private func prepareAutomatic(renew: Bool = false) {
    guard #available(macOS 15.0, *), !automaticBusy, lanRunning, !paused, let lan = local,
      let automatic, automatic.approved
    else { return }
    automaticBusy = true
    automaticStatus = ""
    let generation = automaticGeneration
    certificateQueue.async { [weak self] in
      let result = Result { try automatic.prepare(renew: renew) }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.automaticGeneration == generation, self.local == lan, self.lanRunning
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
          self.ensureBridge()
          let endpoint = try LocalServer(
            lan: lan, port: AutomaticHTTPS.port, web: self.web,
            engine: self.session, identity: cert.identity, automaticHost: cert.host,
            certificates: cert.certificates)
          endpoint.roamingOrigins = { [weak self] in self?.trustedOrigins ?? [] }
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
              self.previousOrigins.insert("https://\(cert.host):8429")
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
    guard !voiceStarting, !localVoiceReady, let lan = local, lanRunning else { return }
    guard #available(macOS 15.0, *) else {
      voiceStatus = "Voice needs macOS 15 or later."
      return
    }
    voiceStarting = true
    retryVoice = Date().addingTimeInterval(30)
    voiceStatus = "Preparing the secure address…"
    let folder = support
    let generation = automaticGeneration
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result { try VoiceIdentity(host: lan.host, folder: folder, renew: renew) }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.automaticGeneration == generation,
          self.voiceStarting, self.local == lan, self.lanRunning else { return }
        do {
          let cert = try result.get()
          let endpoint = try LocalServer(
            lan: lan, port: 8428, web: self.web, engine: self.session, identity: cert.identity)
          endpoint.roamingOrigins = { [weak self] in self?.trustedOrigins ?? [] }
          self.ensureBridge()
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
    guard let bridge = voiceBridge, voiceReady, running else {
      return ["error": "Enable Voice on the Mac first."]
    }
    if message.op == "voiceStart" {
      if message.voiceMode == "skydive" {
        guard message.target == nil, message.confirmation == nil else {
          return ["error": "Invalid Skydive mic request."]
        }
        return bridge.start(id: stream, phone: phone, mode: "skydive") { [weak self] in
          guard let self, self.running, self.voiceReady, self.controls.permission,
            !self.controls.locked else { return false }
          return self.session.phones.contains { $0.owns(phone) && $0.canUseSkydive }
        }
      }
      guard let check = controls.voiceFocus(message.target) else {
        return ["error": "Click a normal text field on your Mac, then tap the mic again."]
      }
      return bridge.start(id: stream, phone: phone, manual: message.confirmation == "manualInput",
        mode: message.voiceMode) {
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
  convenience init() throws {
    let root = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    guard let website = Bundle.main.resourceURL?.appendingPathComponent("Site") else {
      throw CocoaError(.fileNoSuchFile)
    }
    try self.init(support: root.appendingPathComponent("AirControl", isDirectory: true), web: website)
  }
  init(support: URL, web: URL) throws {
    #if !AIRCONTROL_TEST
      if #available(macOS 15, *) { SkydiveAudio.recoverInput() }
    #endif
    self.support = support
    self.web = web
    session = try Pairing(folder: support)
    session.available = false
    automaticNearby = session.automaticNearby
    session.computerName = Host.current().localizedName ?? "Mac"
    previousOrigins = AutomaticHTTPS.savedOrigins(support: support)
    away.onAvailabilityChange = { [weak self] in self?.updateAvailability() }
    session.openAway = { [weak self] in
      guard let self, !self.controls.locked else { return }
      self.openWindow()
      self.showAway = true
    }
    away.origins = { [weak self] in self?.trustedOrigins ?? [] }
    session.consoleLock = { [weak self] in
      guard let self, self.running else { return nil }
      return self.controls.consoleLock
    }
    session.sharingChanged = { [weak self] active in
      self?.signingIn = active
      self?.didChange?()
    }
    session.state = { [weak self] in
      guard let self else { return [:] }
      var result = self.controls.state()
      result["name"] = self.session.displayName
      result["awayHost"] = self.away.host
      result["homeHost"] = self.automaticHost
      if self.localVoiceReady, let name = self.local?.host, LocalServer.validHost(name) {
        result["bonjourHost"] = name
      }
      if self.away.host == nil { result["wifiClientHost"] = self.away.wifiClientHost }
      result["awayState"] = self.away.mode == .off ? "off"
        : self.away.login != nil ? "login" : self.away.failed ? "error"
        : self.away.host != nil ? "ready" : "starting"
      result["voiceEnabled"] = self.voiceReady
      if self.voiceReady, let bridge = self.voiceBridge {
        result["flowRunning"] = bridge.running
        if #available(macOS 15, *) {
          result["skydive"] = SkydiveAudio.remoteState
        }
        if self.lanVoiceReady { result["voiceHost"] = self.automaticHost ?? self.local?.host }
      }
      return result
    }
    screen.allowed = { [weak self] device in
      guard let self, self.running, self.controls.permission, !self.controls.locked
      else { return false }
      return self.session.phones.contains {
        $0.id == device && $0.canViewScreen
      }
    }
    screen.changed = { [weak self] device in
      self?.sharingWith = device
      self?.didChange?()
    }
    session.screenFrame = { [weak self] id, device, quality, cursor in
      self?.screen.read(id, device, quality: quality, separateCursor: cursor) ?? json(["error": "unavailable"])
    }
    session.screenFit = { [weak self] id, device, size in
      self?.screen.fit(id, device, to: size) ?? ["error": "Display scaling is unavailable."]
    }
    session.screenInputAllowed = { [weak self] device in self?.screen.acceptsInput(from: device) == true }
    session.screenCursor = { [weak self] message in
      guard let self else { return nil }
      return self.screen.cursor(at: self.controls.cursorPosition(after: message))
    }
    session.screenEnded = { [weak self] id in self?.screen.end(id) }
    session.voice = { [weak self] message, stream, phone in
      self?.voice(message, stream, phone) ?? ["error": "Voice off"]
    }
    session.voiceEnded = { [weak self] stream in self?.voiceBridge?.disconnect(stream) }
    session.keyboardTarget = { [weak self] in self?.controls.keyboardTarget() ?? [:] }
    session.insertText = { [weak self] message, granted, finish in
      guard let self, self.running else { return finish("AirControl is paused.") }
      self.controls.insertText(message, granted: granted, finish: finish)
    }
    session.perform = { [weak self] m in self?.controls.run(m) }
    session.releaseMouse = { [weak self] in self?.controls.releaseMouse() }
    session.change = { [weak self] in self?.refresh() }
    phones = session.phones
    permission = controls.permission
    picture = phones.isEmpty
  }
  func start() {
    nearby.changed = { [weak self] ready in
      guard let self else { return }
      self.nearbyReady = ready
      self.updateAvailability()
    }
    network()
    // React immediately when the interface comes back. The timer also
    // covers DHCP renewals that leave the system path unchanged.
    paths.pathUpdateHandler = { [weak self] _ in self?.network() }
    paths.start(queue: .main)
    wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.network(force: true) }
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.ticks += 1
      self.session.refreshRequest()
      if self.ticks % 3 == 0 {
        self.network()
        if self.lanRunning && self.voiceWanted && !self.localVoiceReady && !self.voiceStarting
          && Date() >= self.retryVoice {
          self.enableVoice()
        }
      }
      if self.ticks % 3 == 0, Date() >= self.automaticCheck, !self.speaking,
        self.sharingWith == nil, !self.signingIn
      {
        self.recoverHTTPS()
      }
      self.controls.tick()
      if self.opened || self.ticks % 3 == 0 { self.refresh() }
    }
  }
  func stop() {
    paths.cancel()
    timer?.invalidate()
    if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
    away.onAvailabilityChange = {}
    nearby.changed = { _ in }
    nearby.stop()
    wifi.stop()
    session.available = false
    away.stop()
    screen.stop()
    closeLANVoice()
    closeBridge()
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
    if running && opened { session.begin() }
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
  func allowUnlock(_ phone: Peer, _ enabled: Bool) {
    if !enabled {
      do { try session.allowUnlock(phone, false) } catch { failure = true }
      return
    }
    requestSignIn([phone])
  }
  func requestSignIn(_ selection: [Peer]) {
    let phones = selection.filter { $0.canViewScreen && !$0.canUnlock }
    guard !phones.isEmpty, !controls.locked else { return }
    let target = phones.count == 1 ? "device " + phones[0].deviceTag : "\(phones.count) saved devices"
    let context = LAContext()
    context.evaluatePolicy(.deviceOwnerAuthentication,
      localizedReason: "Allow " + target + " to request Mac sign-in. Your Mac password will still be required."
    ) { [weak self] accepted, _ in
      guard accepted else { return }
      DispatchQueue.main.async {
        guard let self, !self.controls.locked, self.running else { return }
        do { try self.session.setSignIn(phones, true) } catch { self.failure = true }
      }
    }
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
  // Away terminates on loopback. A Wi-Fi rebind must never take down its
  // helper, rotate a live invitation or reset the shared phone session.
  private func updateAvailability() {
    if let name = away.wifiClientHost, LocalServer.validAwayHost(name) {
      UserDefaults.standard.set(name, forKey: "aircontrol.wifi.savedOrigin")
    }
    if awayInstallURL != away.address { awayInstallURL = away.address }
    let wasAvailable = session.available
    session.available = running
    if !running {
      screen.stop()
      closeBridge()
      if wasAvailable {
        controls.playback.reset()
        session.resetConnection()
      }
    } else {
      if #available(macOS 15.0, *), awayInstallURL != nil, voiceBridge == nil, privateVoiceWanted {
        // Tailscale provides its own HTTPS. Reuse existing Voice consent
        // without waiting for a LAN address or issuing a certificate.
        ensureBridge()
      }
      if opened && session.invite == nil && (setupOpen ? voiceReady : picture) { session.begin() }
    }
    refresh()
  }
  private func maintainWiFi() {
    #if !AIRCONTROL_TEST
      guard !paused, lanRunning, let lan = local else { wifi.stop(); return }
      wifi.maintain(lan, session, web, support) { [weak self] in self?.wifiOrigins ?? [] }
    #endif
  }
  func network(force: Bool = false, current: LAN? = LAN.current()) {
    let lan = paused ? nil : current
    #if !AIRCONTROL_AWAY_TEST
      if !paused && nearbyEnabled { nearby.start() } else { nearby.stop() }
    #endif
    if paused {
      if !force && !session.available && server == nil { return }
      away.stop()
    } else {
      if force || local != lan { away.networkChanged() }
      startAway()
    }
    if !force, local == lan, (paused || issue != nil && lan == nil || lanRunning || Date() < retryLAN) {
      maintainWiFi()
      return
    }
    retryLAN = Date().addingTimeInterval(9)
    wifi.stop()
    closeLANVoice()
    server?.stop()
    server = nil
    lanRunning = false
    updateAvailability()
    issue = nil
    if paused { return }
    guard let lan else {
      issue = "Join a private Wi-Fi network or choose Away to connect over Tailscale."
      return
    }
    do {
      let created = try LocalServer(lan: lan, port: Self.port, web: web, engine: session)
      server = created
      created.start { [weak self, weak created] problem in
        guard let self, let created, self.server === created else { return }
        self.lanRunning = problem == nil
        self.maintainWiFi()
        if problem != nil { self.closeLANVoice() }
        self.issue = problem
        self.updateAvailability()
        if self.lanRunning {
          if self.voiceWanted { self.enableVoice() }
          if self.automatic?.approved == true {
            self.prepareAutomatic()
          } else if self.automatic?.changedAddress == true {
            self.automaticStatus = "Wi-Fi address changed. Checking your saved network…"
            self.automaticCheck = Date().addingTimeInterval(6)
          }
        }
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
    if let invite = session.invite, running, !directOnly, !waitingForAwayQR {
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
