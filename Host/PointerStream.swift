import CryptoKit
import Foundation
import Network
import os

// A deliberately small same-port WebSocket for ordered pointer, screen or voice records.
// The browser sends short, masked binary records. No extensions or fragmentation.
final class PointerStream {
  private let connection: NWConnection
  private let engine: Pairing
  private var buffer = [UInt8]()
  private var lastActivity: Double?
  private var writes = 0
  private var closing = false
  private var reading = false
  private let log = Logger(subsystem: "app.aircontrol.local.mac", category: "Connection")
  private var kind: String { screenID != nil ? "screen" : voiceID != nil ? "voice" : "pointer" }
  private let voiceID: UUID?
  private let screenID: UUID?
  private let sharingID: UUID?
  private let pointerID: UUID?
  private var display: NWConnection?
  private var displayWrites = 0
  private var negotiation = 0
  private var greeting = Data()
  deinit {
    display?.cancel()
    if let sharingID { engine.endSharing(sharingID) }
    if let voiceID { engine.voiceEnded(voiceID) }
    if let screenID { engine.screenEnded(screenID) }
    if let pointerID { engine.endDrag(pointerID) }
  }
  init(_ connection: NWConnection, _ engine: Pairing, voice: Bool = false, screen: Bool = false,
    sharing: Bool = false) {
    sharingID = sharing ? UUID() : nil
    screenID = screen ? UUID() : nil
    voiceID = voice ? UUID() : nil
    pointerID = voice || screen || sharing ? nil : UUID()
    self.connection = connection
    self.engine = engine
  }

  func start(_ key: String) {
    // RFC 6455 requires SHA-1 for the handshake. Commands use ChaChaPoly.
    let input = Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8)
    let accept = Data(Insecure.SHA1.hash(data: input)).base64EncodedString()
    let lines = [
      "HTTP/1.1 101 Switching Protocols", "Upgrade: websocket",
      "Connection: Upgrade", "Sec-WebSocket-Accept: " + accept, "", "",
    ]
    connection.send(
      content: Data(lines.joined(separator: "\r\n").utf8),
      completion: .contentProcessed { [weak self] error in
        guard let self else { return }
        if error != nil { self.connection.cancel() } else { self.read() }
      })
    checkIdle(5)
  }
  private func checkIdle(_ delay: Double) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self else { return }
      if let id = self.sharingID {
        if self.engine.sharingPhase(id) != .ended { self.checkIdle(0.5) } else { self.connection.cancel() }
        return
      }
      // Five seconds is the deadline for the first authenticated message.
      // A pointer can then sit still while the user dictates. Its next
      // keepalive arrives after eight seconds, even if this timer runs late.
      guard let last = self.lastActivity else {
        self.connection.cancel()
        return
      }
      let remaining = 22 - (self.engine.now - last)
      if remaining > 0 { self.checkIdle(remaining) } else { self.connection.cancel() }
    }
  }
  private func read() {
    guard !reading, !closing else { return }
    // Finish sending the image before pulling a second request off this socket.
    // The phone can receive the image before Network.framework's completion runs.
    if screenID != nil && writes != 0 { return }
    guard consume() else {
      connection.cancel()
      return
    }
    if closing || (screenID != nil && writes != 0) { return }
    reading = true
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
      [weak self] bytes, _, end, error in
      guard let self else { return }
      self.reading = false
      guard !end, error == nil, let bytes, !bytes.isEmpty else {
        if error != nil { self.log.notice("\(self.kind, privacy: .public) socket read failed") }
        self.connection.cancel()
        return
      }
      self.buffer.append(contentsOf: bytes)
      self.read()
    }
  }
  private func consume() -> Bool {
    var offset = 0
    defer { buffer.removeFirst(offset) }
    while buffer.count - offset >= 2 {
      if screenID != nil && writes != 0 { break }
      let opcode = buffer[offset]
      guard [0x82, 0x88, 0x89, 0x8A].contains(opcode), buffer[offset + 1] & 0x80 != 0,
        writes < 48
      else { return false }
      var n = Int(buffer[offset + 1] & 127)
      var i = offset + 2
      if n == 126 && opcode == 0x82 {
        guard buffer.count - i >= 2 else { break }
        n = Int(buffer[i]) * 256 + Int(buffer[i + 1])
        guard (126...(voiceID == nil ? 1024 : 4096)).contains(n) else { return false }
        i += 2
      } else if n > 125 {
        return false
      }
      guard buffer.count - i >= n + 4 else { break }
      let body = Data((0..<n).map { buffer[i + 4 + $0] ^ buffer[i + ($0 % 4)] })
      offset = i + 4 + n
      switch opcode {
      case 0x88:
        closing = true
        send(Data(), 0x88)
        return true
      case 0x89: send(body, 0x8A)
      case 0x8A: break
      default:
        if let sharingID {
          guard share(body, id: sharingID) else { return false }
          continue
        }
        guard let result = engine.handle(
          body, stream: true, voiceID: voiceID, screenID: screenID, pointerID: pointerID)
        else { return false }
        guard result.0 == 200 else {
          log.notice("\(self.kind, privacy: .public) request rejected, status \(result.0, privacy: .public)")
          return false
        }
        lastActivity = engine.now
        send(result.1, 0x82)
      }
    }
    return true
  }
  // Only a locked console and an eligible, authenticated HTTPS device
  // may start Screen Sharing. Apple authenticates the user on this Mac.
  private func share(_ body: Data, id: UUID) -> Bool {
    if let display {
      switch engine.sharingPhase(id) {
      case .ended: return false
      case .controls: return true  // Discard even late input once the Mac unlocks.
      case .login: break
      }
      guard displayWrites < 16, !body.isEmpty else { return false }
      // Pin the viewer to RFB 3.8 and Apple's user authentication. Disallow
      // anonymous access and the legacy VNC-password negotiation.
      switch negotiation {
      case 0:
        guard body == Data("RFB 003.008\n".utf8), !greeting.isEmpty else { return false }
        negotiation = 1
      case 1:
        guard body == Data([30]) else { return false }
        negotiation = 2
      default: break
      }
      displayWrites += 1
      display.send(content: body, completion: .contentProcessed { [weak self] error in
        guard let self else { return }
        self.displayWrites -= 1
        if error != nil { self.connection.cancel() }
      })
      return true
    }
    guard let grant = engine.handle(body, stream: true, sharingID: id),
          grant.0 == 200, engine.sharingPhase(id) == .login else { return false }
    #if AIRCONTROL_TEST
      // An isolated test binary can never talk to the Mac's login service.
      let port: NWEndpoint.Port = 18490
    #else
      let service = Process()
      service.executableURL = URL(fileURLWithPath: "/bin/launchctl")
      service.arguments = ["print", "system/com.apple.screensharing"]
      service.standardOutput = FileHandle.nullDevice
      service.standardError = FileHandle.nullDevice
      do { try service.run() } catch { return false }
      service.waitUntilExit()
      guard service.terminationStatus == 0 else { return false }
      let port: NWEndpoint.Port = 5900
    #endif
    let local = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
    display = local
    local.stateUpdateHandler = { [weak self] state in
      guard let self else { return }
      switch state {
      case .ready:
        guard self.engine.sharingPhase(id) == .login else { self.connection.cancel(); return }
        self.send(grant.1, 0x82) { [weak self] in self?.receiveDisplay(id) }
      case .failed, .waiting, .cancelled: self.connection.cancel()
      default: break
      }
    }
    local.start(queue: .main)
    return true
  }
  private func receiveDisplay(_ id: UUID) {
    display?.receive(minimumIncompleteLength: 1, maximumLength: 65535) {
      [weak self] bytes, _, end, error in
      guard let self else { return }
      guard !end, error == nil, let bytes, !bytes.isEmpty else {
        if error != nil { self.log.notice("\(self.kind, privacy: .public) socket read failed") }
        self.connection.cancel()
        return
      }
      switch self.engine.sharingPhase(id) {
      case .ended: self.connection.cancel(); return
      case .controls:
        // macOS can lock again if Screen Sharing disconnects. Keep the
        // foreground connection, but never forward unlocked desktop frames.
        self.receiveDisplay(id)
        return
      case .login: break
      }
      var output = bytes
      if self.greeting.count < 12 {
        self.greeting.append(bytes)
        if self.greeting.count < 12 { self.receiveDisplay(id); return }
        guard self.greeting.count == 12,
          ["RFB 003.889\n", "RFB 003.008\n"].contains(String(decoding: self.greeting, as: UTF8.self))
        else { self.connection.cancel(); return }
        output = self.greeting
      }
      // At most one outstanding frame. Stop as soon as the owner unlocks,
      // revokes this phone or leaves the view.
      self.send(output, 0x82) { [weak self] in self?.receiveDisplay(id) }
    }
  }
  private func send(_ data: Data, _ opcode: UInt8, sent: (() -> Void)? = nil) {
    let n = data.count
    let header: [UInt8]
    if n < 126 {
      header = [opcode, UInt8(n)]
    } else if n <= 65535 {
      header = [opcode, 126, UInt8(n >> 8), UInt8(n & 255)]
    } else {
      header = [opcode, 127] + withUnsafeBytes(of: UInt64(n).bigEndian) { Array($0) }
    }
    writes += 1
    connection.send(
      content: Data(header) + data,
      completion: .contentProcessed { [weak self] err in
        guard let self else { return }
        self.writes -= 1
        if err != nil || opcode == 0x88 {
          if err != nil { self.log.notice("\(self.kind, privacy: .public) socket write failed") }
          self.connection.cancel()
        } else {
          sent?()
          if self.screenID != nil { self.read() }
        }
      })
  }
}
