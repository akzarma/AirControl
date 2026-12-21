import Foundation
import Network

// Independent of IPv4 leases, certificate renewal and the Tailscale helper.
// A different Bonjour type keeps browser-only remotes from following an
// endpoint that requires Network.framework.
final class NearbyHost {
  private let engine: Pairing
  private var listener: NWListener?
  private var clients = [UUID: NearbyPeer]()
  private var retryAt = Date.distantPast
  var changed: (Bool) -> Void = { _ in }
  init(_ engine: Pairing) { self.engine = engine }
  #if AIRCONTROL_TEST
  var testPort: UInt16? { listener?.port?.rawValue }
  func interruptTests() { for peer in Array(clients.values) { peer.close() } }
  #endif
  func start() {
    guard listener == nil, Date() >= retryAt else { return }
    retryAt = Date().addingTimeInterval(8)
    do {
      let parameters = NearbyLink.parameters
      #if AIRCONTROL_TEST
      parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
      #endif
      let source = try NWListener(using: parameters)
      listener = source
      #if !AIRCONTROL_TEST
      let record = NWTXTRecord(["v": "1", "id": engine.advertisedKey])
      source.service = NWListener.Service(name: engine.serviceName, type: NearbyLink.type,
                                          domain: nil, txtRecord: record)
      #endif
      source.stateUpdateHandler = { [weak self, weak source] state in
        guard let self, let source, self.listener === source else { return }
        switch state {
        case .ready: self.changed(true)
        case .waiting: self.changed(false)
        case .failed, .cancelled: self.stop()
        default: break
        }
      }
      source.newConnectionHandler = { [weak self, weak source] conn in
        guard let self, let source, self.listener === source, self.clients.count < 12,
              self.accepts(conn.endpoint) else { return conn.cancel() }
        let id = UUID()
        let peer = NearbyPeer(conn, self.engine) { [weak self] in self?.clients[id] = nil }
        self.clients[id] = peer
        peer.start()
      }
      source.start(queue: .main)
    } catch { changed(false) }
  }
  private func accepts(_ endpoint: NWEndpoint) -> Bool {
    guard case .hostPort(let host, _) = endpoint else { return false }
    switch host {
    case .ipv6(let ip): return ip.isLinkLocal
    case .ipv4(let ip):
      #if AIRCONTROL_TEST
      if ip == .loopback { return true }
      #endif
      let name = ip.debugDescription.components(separatedBy: "%")[0]
      return ip.isLinkLocal || LAN.current()?.admits(name) == true
    default: return false
    }
  }
  func stop() {
    let old = listener
    listener = nil
    old?.cancel()
    for peer in Array(clients.values) { peer.close() }
    retryAt = .distantPast
    if old != nil { changed(false) }
  }
}

private final class NearbyPeer {
  private let connection: NWConnection
  private let engine: Pairing
  private let ended: () -> Void
  private let pointer = UUID()
  private var screen = UUID()
  private var deadline = Date().addingTimeInterval(8)
  private var closed = false
  private var writes = 0
  private var helloSent = false
  init(_ connection: NWConnection, _ engine: Pairing, ended: @escaping () -> Void) {
    self.connection = connection
    self.engine = engine
    self.ended = ended
  }
  func start() {
    connection.stateUpdateHandler = { [weak self] state in
      switch state {
      case .ready: self?.read()
      case .failed, .cancelled: self?.close()
      default: break
      }
    }
    connection.start(queue: .main)
    timeout()
  }
  func close() {
    guard !closed else { return }
    closed = true
    connection.cancel()
    engine.screenEnded(screen)
    engine.endDrag(pointer)
    ended()
  }
  private func timeout() {
    guard !closed else { return }
    let remaining = deadline.timeIntervalSinceNow
    guard remaining > 0 else { return close() }
    DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in self?.timeout() }
  }
  private func read() {
    NearbyLink.read(connection, limit: 32_768) { [weak self] packet in
      guard let self, !self.closed else { return }
      guard let (id, code, bytes) = packet, let kind = NearbyLink.Kind(rawValue: code),
            self.writes < 20, self.engine.available else { return self.close() }
      switch kind {
      case .hello:
        guard bytes.isEmpty else { return self.close() }
        self.helloSent = true
        self.send(id, 200, self.engine.hello(ui: "", includeLAN: false))
      case .endScreen:
        guard self.helloSent, bytes.isEmpty else { return self.close() }
        self.engine.screenEnded(self.screen)
        self.screen = UUID()
        self.send(id, 200, Data())
      case .control, .pointer, .screen:
        guard self.helloSent, !bytes.isEmpty else { return self.close() }
        let result = self.engine.handle(bytes, stream: kind != .control,
          screenID: kind == .screen ? self.screen : nil,
          pointerID: kind == .pointer ? self.pointer : nil, direct: true,
          deferred: { [weak self] status, data in self?.send(id, status, data) })
        if let (status, data) = result {
          guard status == 200 else { return self.close() }
          self.send(id, status, data)
        }
        self.deadline = Date().addingTimeInterval(18)
      }
      self.read()
    }
  }
  private func send(_ id: UInt32, _ status: Int, _ data: Data) {
    guard !closed else { return }
    writes += 1
    connection.send(content: NearbyLink.frame(id, code: status == 200 ? 0 : 1, data: data),
      completion: .contentProcessed { [weak self] error in
        guard let self else { return }
        self.writes -= 1
        if error != nil { self.close() }
      })
  }
}
