import CryptoKit
import Foundation
import Network

// A deliberately small same-port WebSocket for ordered pointer, screen or voice records.
// The browser sends short, masked binary records. No extensions or fragmentation.
final class PointerStream {
  private let connection: NWConnection
  private let engine: Pairing
  private var buffer = [UInt8]()
  private var lastActivity: Double?
  private var writes = 0
  private var closing = false
  private let voiceID: UUID?
  private let screenID: UUID?
  deinit {
    if let voiceID { engine.voiceEnded(voiceID) }
    if let screenID { engine.screenEnded(screenID) }
  }
  init(_ connection: NWConnection, _ engine: Pairing, voice: Bool = false, screen: Bool = false) {
    screenID = screen ? UUID() : nil
    voiceID = voice ? UUID() : nil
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
    connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) {
      [weak self] bytes, _, end, error in
      guard let self else { return }
      guard !end, error == nil, let bytes, !bytes.isEmpty else {
        self.connection.cancel()
        return
      }
      self.buffer.append(contentsOf: bytes)
      guard self.consume() else {
        self.connection.cancel()
        return
      }
      if !self.closing { self.read() }
    }
  }
  private func consume() -> Bool {
    var offset = 0
    defer { buffer.removeFirst(offset) }
    while buffer.count - offset >= 2 {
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
        // A slow receiver cannot enqueue a backlog of display frames.
        guard screenID == nil || writes == 0 else { return false }
        guard let result = engine.handle(body, stream: true, voiceID: voiceID, screenID: screenID),
          result.0 == 200 else { return false }
        lastActivity = engine.now
        send(result.1, 0x82)
      }
    }
    return true
  }
  private func send(_ data: Data, _ opcode: UInt8) {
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
        if err != nil || opcode == 0x88 { self.connection.cancel() }
      })
  }
}
