import Foundation
import Network
import SwiftUI

// A selection is pinned to the full AirControl public key, never to a
// display name or IP. A new interface can replace its Bonjour endpoint.
final class NearbyClient: ObservableObject {
  struct Mac: Identifiable {
    let id: String
    let name: String
    let endpoint: NWEndpoint
  }
  @Published private(set) var macs: [Mac] = []
  @Published private(set) var selected: String?
  @Published private(set) var issue: String?
  private var saved: String? = UserDefaults.standard.string(forKey: "lastMac")
  private var automatic = true
  private var browser: NWBrowser?
  private var socket: NWConnection?
  private var counter: UInt32 = 0
  private var pending: [UInt32: (Data?) -> Void] = [:]
  private var retry: DispatchWorkItem?
  private var visible = false

  func resume() {
    visible = true
    #if AIRCONTROL_FIXTURE && targetEnvironment(simulator)
    if let data = ProcessInfo.processInfo.environment["NEARBY_FIXTURE"]?.data(using: .utf8),
      let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let id = fields["id"] as? String, Self.validID(id),
      let port = fields["port"] as? UInt16, let number = NWEndpoint.Port(rawValue: port) {
      macs = [Mac(id: id, name: "Test Mac", endpoint: .hostPort(host: .ipv4(.loopback), port: number))]
      if automatic { select(id) }
      return
    }
    #endif
    guard browser == nil else { return }
    let params = NWParameters()
    params.includePeerToPeer = true
    let scan = NWBrowser(for: .bonjourWithTXTRecord(type: NearbyLink.type, domain: nil), using: params)
    browser = scan
    scan.stateUpdateHandler = { [weak self, weak scan] state in
      guard let self, let scan, self.browser === scan else { return }
      switch state {
      case .ready: self.issue = nil
      case .failed, .waiting:
        self.issue = "Allow Local Network access in Settings and keep Wi-Fi on."
        if case .failed = state {
          self.browser = nil
          scan.cancel()
          let task = DispatchWorkItem { [weak self] in if self?.visible == true { self?.resume() } }
          self.retry = task
          DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: task)
        }
      default: break
      }
    }
    scan.browseResultsChangedHandler = { [weak self, weak scan] results, _ in
      guard let self, let scan, self.browser === scan else { return }
      var found: [String: Mac] = [:]
      for result in results {
        guard case .service(let name, _, _, _) = result.endpoint,
          case .bonjour(let txt) = result.metadata, txt.dictionary["v"] == "1",
          let id = txt.dictionary["id"], Self.validID(id) else { continue }
        found[id] = Mac(id: id, name: name, endpoint: result.endpoint)
      }
      self.macs = found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
      if self.automatic, let last = self.saved, found[last] != nil { self.select(last) }
    }
    scan.start(queue: .main)
  }

  static func validID(_ id: String) -> Bool {
    id.utf8.count == 43 && id.range(of: #"^[a-zA-Z0-9_-]{43}$"#, options: .regularExpression) != nil
  }
  func select(_ id: String?) {
    automatic = false
    disconnect()
    selected = id
  }
  func remember(_ id: String) {
    guard id == selected else { return }
    saved = id
    UserDefaults.standard.set(id, forKey: "lastMac")
  }
  func forget(_ id: String) {
    guard id == selected else { return }
    if saved == id {
      saved = nil
      UserDefaults.standard.removeObject(forKey: "lastMac")
    }
    select(nil)
  }
  func pause() {
    visible = false
    retry?.cancel()
    browser?.cancel()
    browser = nil
    macs = []
    disconnect()
  }
  private func disconnect() {
    let last = socket
    socket = nil
    last?.cancel()
    let replies = pending
    pending.removeAll()
    for callback in replies.values { callback(nil) }
  }

  private func open(_ mac: Mac) -> NWConnection {
    let value = NWConnection(to: mac.endpoint, using: NearbyLink.parameters)
    socket = value
    value.stateUpdateHandler = { [weak self, weak value] state in
      guard let self, let value, self.socket === value else { return }
      switch state {
      case .ready: self.read(value)
      case .cancelled, .failed: self.disconnect()
      default: break
      }
    }
    value.viabilityUpdateHandler = { [weak self, weak value] viable in
      if !viable, let self, let value, self.socket === value, case .ready = value.state { self.disconnect() }
    }
    value.start(queue: .main)
    return value
  }
  private func read(_ value: NWConnection) {
    NearbyLink.read(value, limit: 4_194_304) { [weak self, weak value] packet in
      guard let self, let value, self.socket === value else { return }
      guard let (number, code, data) = packet, let reply = self.pending.removeValue(forKey: number)
      else { return self.disconnect() }
      reply(code == 0 ? data : nil)
      if self.socket === value { self.read(value) }
    }
  }
  func request(_ kind: NearbyLink.Kind, _ bytes: Data, mac: String, reply: @escaping (Data?) -> Void) {
    guard visible, mac == selected, bytes.count <= 32768, pending.count < 24 else { return reply(nil) }
    // Never buffer controls waiting for a future reconnection. Only a fresh
    // read-only handshake may open a link, then the web app rechecks the key.
    if socket == nil, kind == .hello, let target = macs.first(where: { $0.id == mac }) {
      _ = open(target)
    }
    guard let value = socket else { return reply(nil) }
    counter &+= 1
    let number = counter
    pending[number] = reply
    value.send(content: NearbyLink.frame(number, code: kind.rawValue, data: bytes),
      completion: .contentProcessed { [weak self, weak value] error in
        if error != nil, let self, let value, self.socket === value { self.disconnect() }
      })
    DispatchQueue.main.asyncAfter(deadline: .now() + (kind == .pointer ? 1.8 : 7)) { [weak self] in
      if let self, self.pending[number] != nil { self.disconnect() }
    }
  }
}
