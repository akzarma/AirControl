import Darwin
import Foundation
import Network
import Security
import SystemConfiguration
import dnssd

struct LAN: Equatable {
  let ip: String
  let mask: UInt32
  let interface: String
  let host: String
  static func number(_ ip: String) -> UInt32? {
    var value = in_addr()
    guard inet_pton(AF_INET, ip, &value) == 1 else { return nil }
    return UInt32(bigEndian: value.s_addr)
  }
  static func isLocal(_ v: UInt32) -> Bool {
    v >> 24 == 10 || v >> 20 == 0xac1 || v >> 16 == 0xc0a8
  }
  func admits(_ peer: String) -> Bool {
    guard let a = Self.number(ip), let b = Self.number(peer), mask != 0 else { return false }
    #if AIRCONTROL_TEST
      if interface == "lo0" { return a == b && peer == "127.0.0.1" }
    #endif
    return Self.isLocal(a) && Self.isLocal(b) && (a & mask) == (b & mask)
  }
  static func current() -> LAN? {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return nil }
    defer { freeifaddrs(list) }
    var results: [LAN] = []
    var cursor = list
    while let item = cursor?.pointee {
      cursor = item.ifa_next
      let name = String(cString: item.ifa_name)
      guard name.hasPrefix("en"), Int(name.dropFirst(2)) != nil,
        item.ifa_flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
        let addr = item.ifa_addr, addr.pointee.sa_family == AF_INET,
        let mask = item.ifa_netmask
      else { continue }
      var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
      var v4 = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
      guard isLocal(UInt32(bigEndian: v4.s_addr)),
        inet_ntop(AF_INET, &v4, &buffer, socklen_t(buffer.count)) != nil
      else { continue }
      let bits = mask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
        UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
      }
      guard bits != 0 else { continue }
      let ip = String(cString: buffer)
      let local =
        (SCDynamicStoreCopyLocalHostName(nil) as String?).map { $0.lowercased() + ".local" } ?? ip
      results.append(LAN(ip: ip, mask: bits, interface: name, host: local))
    }
    // en0 can remain up with its old lease when a Mac joins a hotspot
    // through another adapter. Follow the active physical route first.
    if let store = SCDynamicStoreCreate(nil, "AirControl" as CFString, nil, nil),
      let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
      let primary = global["PrimaryInterface"] as? String,
      let match = results.first(where: { $0.interface == primary }) { return match }
    return results.first { $0.interface == "en0" } ?? results.first
  }
}

private let mime = [
  "/": "text/html; charset=utf-8", "/mic-worklet.js": "text/javascript; charset=utf-8",
  "/worker.js": "text/javascript; charset=utf-8", "/app.js": "text/javascript; charset=utf-8",
  "/style.css": "text/css; charset=utf-8",
  "/icon-180.png": "image/png", "/icon-192.png": "image/png", "/icon-512.png": "image/png",
  "/app.webmanifest": "application/manifest+json", "/licenses.txt": "text/plain; charset=utf-8",
]
final class LocalServer {
  private let listener: NWListener
  let lan: LAN
  private let port: UInt16
  private let engine: Pairing
  private var files: [String: Data] = [:]
  private let revision: String
  private let styleHash: String
  private let secure: Bool
  private let automaticHost: String?
  private let bridgeToken: String?
  var boundPort: UInt16? { listener.port?.rawValue }
  private(set) var awayHost: String?
  private var wifiHost: String?
  // Reuse the existing Home Screen key only from this Mac’s own HTTPS sites.
  var roamingOrigins: () -> Set<String> = { [] }
  private var addresses: [String] {
    if let wifiHost { return [wifiHost + ":8431"] }
    if bridgeToken != nil { return awayHost.map { [$0 + ":8430"] } ?? [] }
    return (automaticHost.map { [$0] } ?? [lan.ip, lan.host]).map { "\($0):\(port)" }
  }
  func activateBridge(_ host: String) -> Bool {
    guard bridgeToken != nil, Self.validAwayHost(host) else { return false }
    awayHost = host
    return true
  }
  func activateWiFi(_ host: String) -> Bool {
    guard bridgeToken != nil, awayHost == nil, Self.validHost(host) else { return false }
    wifiHost = host
    return true
  }
  private var origin: String { secure ? "https://" : "http://" }
  var setupCertificate: Data?
  var voiceCertificateName: String?
  private var clients: [ObjectIdentifier: NWConnection] = [:]
  private var alive = true
  private var discovery: NWBrowser?
  private var registration: DNSServiceRef?
  private static let serviceType = "_aircontrol._tcp"
  private var streams = [ObjectIdentifier: PointerStream]()

  init(
    lan: LAN, port: UInt16, web: URL, engine: Pairing, identity: SecIdentity? = nil,
    automaticHost: String? = nil, certificates: [SecCertificate] = [], bridgeToken: String? = nil
  ) throws {
    if let bridgeToken {
      guard bridgeToken.count == 32, lan.ip == "127.0.0.1", lan.interface == "lo0", port == 0,
        automaticHost == nil, identity == nil
      else { throw URLError(.badURL) }
    }
    self.bridgeToken = bridgeToken
    if let automaticHost {
      guard Self.validAutomaticHost(automaticHost), identity != nil, !certificates.isEmpty else {
        throw URLError(.badURL)
      }
    }
    self.automaticHost = automaticHost
    let spec = try String(contentsOf: web.appendingPathComponent("revision.txt"), encoding: .utf8)
      .components(separatedBy: "\n")
    guard spec.count == 2, spec[0].count == 24, spec[0].allSatisfy({ $0.isHexDigit }),
      Data(base64Encoded: spec[1])?.count == 32
    else { throw CocoaError(.fileReadCorruptFile) }
    revision = spec[0]
    styleHash = spec[1]
    self.lan = lan
    self.port = port
    self.engine = engine
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    secure = identity != nil || bridgeToken != nil
    var tls: NWProtocolTLS.Options?
    if let identity {
      let credentials =
        certificates.isEmpty
        ? sec_identity_create(identity)
        : sec_identity_create_with_certificates(
          identity, Array(certificates.dropFirst()) as CFArray)
      guard let local = credentials else {
        throw URLError(.serverCertificateUntrusted)
      }
      let options = NWProtocolTLS.Options()
      sec_protocol_options_set_local_identity(options.securityProtocolOptions, local)
      sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)
      tls = options
    }
    let params = NWParameters(tls: tls, tcp: tcp)
    guard let address = IPv4Address(lan.ip), let portNumber = NWEndpoint.Port(rawValue: port) else {
      throw URLError(.badURL)
    }
    params.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: portNumber)
    params.allowLocalEndpointReuse = true
    params.includePeerToPeer = false
    listener = try NWListener(using: params)
    for name in try FileManager.default.contentsOfDirectory(atPath: web.path)
    where name.hasPrefix("launch-") && name.hasSuffix(".png") {
      files["/" + name] = try Data(contentsOf: web.appendingPathComponent(name))
    }
    for path in mime.keys {
      let file = web.appendingPathComponent(path == "/" ? "index.html" : String(path.dropFirst()))
      files[path] = try Data(contentsOf: file)
    }
  }
  func start(_ status: @escaping (String?) -> Void) {
    listener.stateUpdateHandler = { [weak self] state in
      guard let self, self.alive else { return }
      switch state {
      case .ready:
        #if !AIRCONTROL_TEST
          if !self.secure && self.discovery == nil { self.discover() }
        #endif
        status(nil)
      case .failed(let e), .waiting(let e):
        self.stopDiscovery()
        status(e.localizedDescription)
      default: break
      }
    }
    listener.newConnectionHandler = { [weak self] c in
      guard let self, self.alive, self.clients.count < 32,
        case .hostPort(.ipv4(let peer), _) = c.endpoint,
        (self.bridgeToken != nil
          ? peer == IPv4Address.loopback
          : self.lan.admits(peer.debugDescription.components(separatedBy: "%")[0]))
      else {
        c.cancel()
        return
      }
      let id = ObjectIdentifier(c)
      self.clients[id] = c
      c.stateUpdateHandler = { [weak self] state in
        switch state {
        case .cancelled, .failed:
          self?.clients.removeValue(forKey: id)
          self?.streams.removeValue(forKey: id)
        default: break
        }
      }
      c.start(queue: .main)
      DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak c, weak self] in
        if self?.streams[id] == nil { c?.cancel() }
      }
      self.read(c, Data())
    }
    listener.start(queue: .main)
  }
  // Only Macs explicitly publishing this service appear in the picker.
  // No probing other hosts. Never use an advertisement as authorization.
  private func discover() {
    // The TCP listener is deliberately bound to one IPv4 address. Publish
    // the matching port explicitly on that same interface. A wildcard
    // listener would also accept traffic from unrelated interfaces.
    let index = if_nametoindex(lan.interface)
    guard index != 0 else { return }
    let record = NWTXTRecord(["host": lan.host, "v": "1"]).data
    var service: DNSServiceRef?
    let result = record.withUnsafeBytes { bytes in
      DNSServiceRegister(
        &service, 0, index, engine.serviceName, Self.serviceType, "local.", nil,
        UInt16(port).bigEndian, UInt16(bytes.count), bytes.baseAddress, nil, nil)
    }
    if result == kDNSServiceErr_NoError, let service {
      if DNSServiceSetDispatchQueue(service, .main) == kDNSServiceErr_NoError {
        registration = service
      } else {
        DNSServiceRefDeallocate(service)
      }
    }
    let browser = NWBrowser(
      for: .bonjourWithTXTRecord(type: Self.serviceType, domain: "local."), using: .tcp)
    discovery = browser
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      guard let self, self.alive else { return }
      var found: [String: String] = [:]
      for result in results {
        guard result.interfaces.contains(where: { $0.name == self.lan.interface }),
          case .service(let name, _, _, _) = result.endpoint,
          case .bonjour(let info) = result.metadata, info.dictionary["v"] == "1",
          let host = info.dictionary["host"]?.lowercased(),
          Self.validHost(host), host != self.lan.host
        else { continue }
        found[host] = name
      }
      self.engine.nearby = found.keys.sorted().prefix(32).map {
        ["host": $0, "name": found[$0] ?? $0]
      }
    }
    browser.start(queue: .main)
  }
  static func validAutomaticHost(_ host: String) -> Bool {
    host.range(
      of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.lancert\.dev\z"#, options: .regularExpression)
      != nil
  }
  static func validAwayHost(_ host: String) -> Bool {
    host.range(
      of: #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.){2}ts\.net\z"#, options: .regularExpression)
      != nil
  }
  static func validHost(_ host: String) -> Bool {
    host.range(of: #"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.local\z"#, options: .regularExpression)
      != nil
  }
  private func stopDiscovery() {
    if let registration { DNSServiceRefDeallocate(registration) }
    registration = nil
    discovery?.cancel()
    discovery = nil
    if !secure { engine.nearby = [] }
  }
  func stop() {
    alive = false
    stopDiscovery()
    listener.cancel()
    for c in clients.values { c.cancel() }
    clients.removeAll()
    streams.removeAll()
  }
  private func read(_ c: NWConnection, _ existing: Data) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] bytes, _, end, err in
      guard let self, self.alive, err == nil, let bytes, !bytes.isEmpty else {
        c.cancel()
        return
      }
      let data = existing + bytes
      guard data.count <= 16384 else {
        self.send(c, 413)
        return
      }
      guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
        if end { c.cancel() } else { self.read(c, data) }
        return
      }
      guard let head = String(data: data[..<split.lowerBound], encoding: .utf8) else {
        self.send(c, 400)
        return
      }
      let lines = head.components(separatedBy: "\r\n")
      let req = lines[0].split(separator: " ").map(String.init)
      guard req.count == 3, req[2] == "HTTP/1.1" else {
        self.send(c, 400)
        return
      }
      var h = [String: String]()
      for line in lines.dropFirst() {
        guard let colon = line.firstIndex(of: ":") else {
          self.send(c, 400)
          return
        }
        let key = line[..<colon].lowercased()
        if h[key] != nil && [
          "host", "origin", "content-length", "content-type", "x-aircontrol-bridge", "x-aircontrol-peer",
        ].contains(key) {
          self.send(c, 400)
          return
        }
        h[key] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      }
      let host = h["host"]?.lowercased() ?? ""
      guard self.addresses.contains(host), h["transfer-encoding"] == nil else {
        self.send(c, 403)
        return
      }
      if let token = self.bridgeToken,
        h["x-aircontrol-bridge"] != token || h["x-aircontrol-peer"]?.isEmpty != false
      {
        self.send(c, 403)
        return
      }
      let path = req[1].components(separatedBy: "?")[0]
      let source = h["origin"]?.lowercased()
      let roaming = self.secure && source != self.origin + host
        && source.map { self.roamingOrigins().contains($0) } == true
      let trusted = source == self.origin + host || roaming
      // Wi-Fi recovery is only for this Mac's installed HTTPS remotes.
      // Require an existing origin and a saved key, even with auto-join on.
      if self.wifiHost != nil && !roaming {
        self.send(c, 403)
        return
      }
      if req[0] == "OPTIONS", path == "/control", roaming,
        h["access-control-request-method"] == "POST"
      {
        self.send(c, 200, setupOrigin: source, preflight: true)
        return
      }
      if req[0] == "GET" {
        if path == "/pointer" || path == "/screen" ||
          (self.secure && (path == "/voice" || path == "/sharing")) {
          guard self.streams.count < 16, trusted,
            h["upgrade"]?.lowercased() == "websocket",
            h["connection"]?.lowercased().split(separator: ",").contains(where: {
              $0.trimmingCharacters(in: .whitespaces) == "upgrade"
            }) == true,
            h["sec-websocket-version"] == "13",
            let key = h["sec-websocket-key"], Data(base64Encoded: key)?.count == 16,
            data.endIndex == split.upperBound
          else {
            self.send(c, 403)
            return
          }
          let pipe = PointerStream(c, engine, voice: path == "/voice", screen: path == "/screen",
            sharing: path == "/sharing")
          self.streams[ObjectIdentifier(c)] = pipe
          pipe.start(key)
        } else if path == "/voice-ready", self.secure {
          // Only a fixed, public readiness signal is shared with this Mac's
          // setup page. Pairing, app files and commands remain same-origin.
          let allowed = ["http://\(self.lan.host):8427", "http://\(self.lan.ip):8427"]
          guard let source = h["origin"]?.lowercased(), allowed.contains(source) else {
            self.send(c, 403)
            return
          }
          self.send(c, 200, Data("ready".utf8), setupOrigin: source)
        } else if path == "/voice-status", !self.secure {
          // Diagnostics on the setup page still work if the phone can't yet
          // establish TLS. The certificate itself needs an open setup panel.
          self.send(
            c, 200,
            json([
              "enabled": self.voiceCertificateName != nil,
              "name": self.voiceCertificateName ?? "",
              "download": self.setupCertificate != nil,
            ]), "application/json")
        } else if path == "/aircontrol.cer", !self.secure, let cert = self.setupCertificate {
          self.send(c, 200, cert, "application/x-x509-ca-cert")
        } else if path == "/hello" {
          self.send(c, 200, self.engine.hello(ui: self.revision), "application/json",
            setupOrigin: roaming ? source : nil)
        } else if let page = self.files[path] {
          let type = mime[path] ?? "image/png"
          // Only content-addressed static resources are immutable. Revalidate
          // the page on every navigation so an update takes effect on reload.
          let immutable = path != "/" && req[1] == path + "?v=" + self.revision
          let policy = immutable ? "private, max-age=31536000, immutable" : "private, no-cache"
          let tag = "\"" + self.revision + "\""
          let unchanged = h["if-none-match"] == tag
          self.send(
            c, unchanged ? 304 : 200, unchanged ? Data() : page, type, cache: policy, tag: tag)
        } else {
          self.send(c, 404)
        }
        return
      }
      guard req[0] == "POST", path == "/control",
        trusted,
        h["content-type"]?.lowercased() == "application/json",
        let length = Int(h["content-length"] ?? ""), (1...12288).contains(length)
      else {
        self.send(c, 403)
        return
      }
      let body = Data(data[split.upperBound...])
      if body.count < length && !end {
        self.read(c, data)
        return
      }
      guard body.count == length else {
        self.send(c, 400)
        return
      }
      var cookie: String?
      let name = "__Host-AirControlSetup="
      var home: String?
      var install: ((String) -> Void)?
      if self.secure && !roaming {
        home = h["cookie"]?.components(separatedBy: ";")
          .map { $0.trimmingCharacters(in: .whitespaces) }
          .first(where: { $0.hasPrefix(name) }).map { String($0.dropFirst(name.count)) }
        install = { token in
          // This single-use installation cookie has no bearing on a saved key.
          let age = token.isEmpty ? "0" : "34560000"
          cookie = name + token + "; Max-Age=" + age + "; Secure; HttpOnly; SameSite=Strict; Path=/"
        }
      }
      guard case .hostPort(.ipv4(let address), _) = c.endpoint else {
        self.send(c, 403)
        return
      }
      let reply: (Int, Data) -> Void = { status, data in
        self.send(c, status, data, setupOrigin: roaming ? source : nil, cookie: cookie)
      }
      if let result = self.engine.handle(
        body, address: self.bridgeToken == nil ? address.debugDescription : h["x-aircontrol-peer"]!,
        home: home, install: install, roaming: roaming, ui: self.revision,
        download: self.secure ? { self.uiPackage } : nil, deferred: reply)
      {
        reply(result.0, result.1)
      }
    }
  }
  // Fixed list of public resources. No URLs, cookies, launch links, service
  // worker or arbitrary file names are accepted from the client.
  private lazy var uiPackage: Data = {
    let paths = ["/", "/app.js", "/style.css", "/mic-worklet.js", "/app.webmanifest",
      "/icon-180.png", "/icon-192.png", "/icon-512.png"]
    return json(["revision": revision, "policy": policy,
      "files": Dictionary(uniqueKeysWithValues: paths.map { ($0, files[$0]?.base64EncodedString() ?? "") })])
  }()
  private var policy: String {
    let socket = secure ? "wss" : "ws"
    let probe = secure ? "" : " https://\(lan.host):8428/voice-ready"
    let connections = addresses.map { "\(socket)://\($0)" }.joined(separator: " ")
    #if AIRCONTROL_AWAY_TEST
      let destinations = ["*.ts.net:8430", "*.lancert.dev:8429", "*.local:8428", "127.0.0.1:18439"]
    #else
      let destinations = ["*.ts.net:8430", "*.lancert.dev:8429", "*.local:8428"]
    #endif
    let routes = secure ? destinations.map {
      " https://\($0)/hello https://\($0)/control wss://\($0)/pointer wss://\($0)/screen wss://\($0)/voice wss://\($0)/sharing"
    }.joined() + " https://*.local:8431/wifi" : ""
    return "default-src 'none'; script-src 'self'; worker-src 'self'; style-src 'self' 'sha256-\(styleHash)'; img-src 'self'; connect-src 'self' \(connections)\(probe)\(routes); manifest-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"
  }
  private func send(
    _ c: NWConnection, _ code: Int, _ body: Data = Data(), _ type: String = "text/plain",
    cache: String = "no-store", tag: String? = nil, setupOrigin: String? = nil,
    cookie: String? = nil, preflight: Bool = false
  ) {
    let line = String(code) + " " + (code == 200 ? "OK" : code == 304 ? "Not Modified" : "Error")
    var headers = [
      "HTTP/1.1 " + line, "Content-Type: " + type,
      "Connection: close", "Cache-Control: " + cache, "X-Content-Type-Options: nosniff",
      "Referrer-Policy: no-referrer", "X-Frame-Options: DENY",
      "Cross-Origin-Resource-Policy: same-origin",
      "Content-Security-Policy: " + policy,
      "Permissions-Policy: camera=(), microphone=\(secure ? "(self)" : "()"), geolocation=()",
    ]
    if let cookie { headers.append("Set-Cookie: " + cookie) }
    if let setupOrigin { headers.append("Access-Control-Allow-Origin: " + setupOrigin) }
    if preflight {
      headers += ["Access-Control-Allow-Methods: POST", "Access-Control-Allow-Headers: Content-Type",
        "Access-Control-Max-Age: 600", "Vary: Origin"]
    }
    if let tag { headers += ["ETag: " + tag, "X-AirControl-Revision: " + revision] }
    if code != 304 { headers.append("Content-Length: \(body.count)") }
    headers += ["", ""]
    c.send(
      content: Data(headers.joined(separator: "\r\n").utf8) + body,
      contentContext: .finalMessage, isComplete: true,
      completion: .contentProcessed { [weak c] error in
        guard let c else { return }
        guard error == nil else { return c.cancel() }
        // The send callback means the network stack accepted the bytes. Let
        // TCP and TLS finish writing before reclaiming a successfully sent reply.
        c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, ended, error in
          if ended || error != nil { c.cancel() }
        }
      })
  }
}
