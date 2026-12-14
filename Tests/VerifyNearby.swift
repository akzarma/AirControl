import Foundation
import Network

// Only talk to the Mac whose full public key the caller already knows.
// No pairing, screen requests, controls or persistent state are involved.
@main struct VerifyNearby {
  static func main() {
    guard CommandLine.arguments.count == 2 else { exit(64) }
    let expected = CommandLine.arguments[1]
    let params = NWParameters()
    params.includePeerToPeer = true
    let browser = NWBrowser(for: .bonjourWithTXTRecord(type: NearbyLink.type, domain: nil), using: params)
    var client: NWConnection?
    browser.browseResultsChangedHandler = { results, _ in
      for item in results {
        guard client == nil, case let .bonjour(record) = item.metadata,
          record.dictionary["id"] == expected, record.dictionary["v"] == "1" else { continue }
        print("Discovered the configured AirControl service")
        let link = NWConnection(to: item.endpoint, using: NearbyLink.parameters)
        client = link
        link.stateUpdateHandler = { state in
          switch state {
          case .failed(let e): print(e); exit(2)
          case .ready:
            link.send(content: NearbyLink.frame(1, code: 0, data: Data()), completion: .contentProcessed { _ in })
            NearbyLink.read(link, limit: 2048) { packet in
              guard let (id, status, data) = packet, id == 1, status == 0,
                  let h = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let key = h["key"] as? String,
                  key.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "") == expected
              else { print("Invalid hello"); exit(3) }
              print("PASS · Bonjour and hello match the existing Mac identity")
              exit(0)
            }
          default: break
          }
        }
        link.start(queue: .main)
      }
    }
    browser.stateUpdateHandler = { state in
      if case .failed(let issue) = state { print(issue); exit(1) }
    }
    browser.start(queue: .main)
    DispatchQueue.main.asyncAfter(deadline: .now() + 14) { print("No response from this Mac"); exit(4) }
    withExtendedLifetime(browser) { dispatchMain() }
  }
}
