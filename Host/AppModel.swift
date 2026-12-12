import Cocoa
import CoreImage.CIFilterBuiltins
import Network
import SwiftUI

final class AppModel: ObservableObject {
  static let port: UInt16 = 8427
  let session: Pairing
  private let controls = Controls()
  private var server: LocalServer?
  private var timer: Timer?
  private var opened = false
  private var imageTicket: String?
  private var ticks = 0
  var didChange: (() -> Void)?
  @Published var running = false
  @Published var paused = UserDefaults.standard.bool(forKey: "paused")
  @Published var permission = false
  @Published var issue: String?
  @Published var qr: NSImage?
  @Published var ticketTime = 0
  @Published var phones: [Peer] = []
  @Published var active: Set<String> = []
  @Published var awake = 0
  @Published var picture = true
  @Published var copied = false
  @Published var failure = false
  var local: LAN? { server?.lan }
  var address: String { (local?.ip ?? "") + ":\(Self.port)" }
  var stableAddress: String { (local?.host ?? "") + ":\(Self.port)" }
  var code: String? { ticketTime > 0 ? session.invite?.pin : nil }
  var accessURL: String { "http://" + stableAddress }
  private let web: URL
  init() throws {
    let root = try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    session = try Pairing(folder: root.appendingPathComponent("AirControl", isDirectory: true))
    guard let website = Bundle.main.resourceURL?.appendingPathComponent("Site") else {
      throw CocoaError(.fileNoSuchFile)
    }
    web = website
    session.state = { [weak self] in self?.controls.state() ?? [:] }
    session.keyboardTarget = { [weak self] in self?.controls.keyboardTarget() ?? [:] }
    session.perform = { [weak self] m in self?.controls.run(m) }
    session.change = { [weak self] in self?.refresh() }
    phones = session.phones
    permission = controls.permission
    picture = phones.isEmpty
  }
  func start() {
    network()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.ticks += 1
      if self.ticks % 3 == 0 { self.network() }
      self.controls.tick()
      if self.opened || self.ticks % 3 == 0 { self.refresh() }
    }
  }
  func stop() {
    timer?.invalidate()
    server?.stop()
    controls.endAwake()
  }
  func show() {
    opened = true
    refresh()
    if phones.isEmpty && code == nil { newInvite() }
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
  func edit(_ phone: Peer, alias: String, pointer: Bool) {
    do { try session.edit(phone.id, alias: alias, pointer: pointer) } catch { failure = true }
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
    if !force && local == lan && (server != nil || paused || issue != nil) { return }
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
        if self.running && self.picture && self.opened { self.newInvite() } else { self.refresh() }
      }
    } catch { issue = error.localizedDescription }
  }
  private func refresh() {
    let allowed = controls.permission
    if allowed != permission { permission = allowed }
    if awake != controls.awake { awake = controls.awake }
    if phones != session.phones {
      if phones.count < session.phones.count { picture = false }
      phones = session.phones
    }
    let online = Set(session.lastSeen.compactMap { session.now - $0.value < 10 ? $0.key : nil })
    if active != online { active = online }
    let left = session.invite?.remaining ?? 0
    if ticketTime != left { ticketTime = left }
    if let invite = session.invite, left > 0 {
      if invite.ticket != imageTicket {
        imageTicket = invite.ticket
        let link = accessURL + "/#v1." + session.advertisedKey + "." + invite.ticket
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
