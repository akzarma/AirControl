import Foundation
import Network

// Bonjour endpoints retain their interface scope. Never resolve the service
// to a cached IP or assume it will be reachable on the infrastructure Wi-Fi.
enum NearbyLink {
  static let type = "_airnear._tcp"
  static var parameters: NWParameters {
    let tcp = NWProtocolTCP.Options()
    tcp.noDelay = true
    tcp.connectionTimeout = 6
    let p = NWParameters(tls: nil, tcp: tcp)
    p.includePeerToPeer = true
    return p
  }
  enum Kind: UInt8 {
    case hello, control, pointer, screen, endScreen
  }
  // One request per record. The request ID allows a slow text edit to
  // finish after a newer pointer acknowledgement. All commands and replies
  // use the same application-layer authenticated encryption as the PWA.
  static func frame(_ id: UInt32, code: UInt8, data: Data) -> Data {
    var bytes = Data()
    for value in [UInt32(data.count), id] {
      withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) }
    }
    bytes.append(code)
    bytes.append(data)
    return bytes
  }
  static func read(_ connection: NWConnection, limit: Int,
    receive: @escaping ((UInt32, UInt8, Data)?) -> Void) {
    connection.receive(minimumIncompleteLength: 9, maximumLength: 9) { header, _, _, error in
      guard error == nil, let header, header.count == 9 else { return receive(nil) }
      let count = Int(header.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
      let id = header.dropFirst(4).prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
      let code = header.last!
      guard count <= limit else { return receive(nil) }
      guard count > 0 else { return receive((id, code, Data())) }
      connection.receive(minimumIncompleteLength: count, maximumLength: count) { body, _, _, error in
        guard error == nil, let body, body.count == count else { return receive(nil) }
        receive((id, code, body))
      }
    }
  }
}
