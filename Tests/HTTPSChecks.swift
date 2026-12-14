import Foundation

// No DNS registration, CA call, actual certificate or global state in this test.
@main struct AutomaticHTTPSTest {
  static func main() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let home = AutomaticHTTPS(support: root, ip: "192.168.1.21")
    let moved = AutomaticHTTPS(support: root, ip: "192.168.1.22")
    let outside = AutomaticHTTPS(support: root, ip: "192.0.2.1")
    let helper = root.appendingPathComponent("test-helper")
    let log = home.config.appendingPathComponent("arguments")
    let mock = """
      #!/bin/sh
      set -eu
      test "$1" = "--config-dir"
      printf '%s\\n' "$@" > "$2/arguments"
      exit 1
      """
    try mock.write(to: helper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    for config in [outside, home] {
      do {
        _ = try config.prepare(renew: false, helper: helper)
        fatalError("No consent")
      } catch AutomaticHTTPS.Failure.disabled {}
    }
    do {
      try outside.enable()
      fatalError("Not a local address")
    } catch AutomaticHTTPS.Failure.disabled {}
    let first = Data(repeating: 1, count: 32)
    let other = Data(repeating: 2, count: 32)
    let network = LAN(ip: moved.ip, mask: 0xffffff00, interface: "en0", host: "test.local")
    let different = LAN(ip: "192.168.9.5", mask: network.mask, interface: "en0", host: network.host)
    let elsewhere = AutomaticHTTPS(support: root, ip: different.ip)
    try home.enable(fingerprint: first)
    precondition(moved.canRecover(network, fingerprint: first))
    precondition(!moved.canRecover(network, fingerprint: nil))
    precondition(!moved.canRecover(network, fingerprint: other))
    precondition(!elsewhere.canRecover(different, fingerprint: first))
    try home.followNetworks(true)
    precondition(elsewhere.canRecover(different, fingerprint: other))
    precondition(elsewhere.canRecover(different, fingerprint: nil))
    for (ip, iface) in [("192.0.2.1", "en0"), ("100.64.0.1", "en0"), ("10.0.1.2", "utun2"),
                        ("169.254.1.2", "en3"), ("127.0.0.1", "lo0")] {
      let invalid = LAN(ip: ip, mask: network.mask, interface: iface, host: network.host)
      precondition(!AutomaticHTTPS(support: root, ip: ip).canRecover(invalid, fingerprint: first))
    }
    try elsewhere.enable(fingerprint: other)
    precondition(moved.canRecover(network, fingerprint: first))
    try elsewhere.followNetworks(false)
    precondition(!moved.canRecover(network, fingerprint: first))
    try home.enable(fingerprint: first)
    try home.followNetworks(true)
    print("PASS · travelling across routers, returning home, private address limits and opt-out")
    let certs = home.config.appendingPathComponent("certs")
    try FileManager.default.createDirectory(at: certs, withIntermediateDirectories: true)
    for name in ["previous-demo.lancert.dev", "not-ours.example.org"] {
      try FileManager.default.createDirectory(
        at: certs.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    try moved.enable(fingerprint: first)
    precondition(moved.approved && home.changedAddress)
    // A private-only cold start has no current LAN from which to read consent.
    precondition(AutomaticHTTPS.savedOrigins(support: root) == ["https://previous-demo.lancert.dev:8429"])
    try AutomaticHTTPS.disable(support: root)
    precondition(AutomaticHTTPS.savedOrigins(support: root).isEmpty)
    precondition(!home.followsNetworks && !moved.canRecover(network, fingerprint: first))
    precondition(!moved.canRecover(network, fingerprint: first))
    try home.enable()
    precondition(!home.followsNetworks)
    precondition(!moved.canRecover(network, fingerprint: first))
    print("PASS · DHCP recovery checks the home router, subnet and active consent")
    precondition(home.approved && moved.changedAddress && !moved.approved)
    for renew in [false, true] {
      do {
        _ = try home.prepare(renew: renew, helper: helper)
        fatalError("Failed helper must not start HTTPS")
      } catch AutomaticHTTPS.Failure.issue {}
      let argv = try String(contentsOf: log, encoding: .utf8).components(separatedBy: "\n")
      let args =
        ["--config-dir", home.config.path]
        + (renew ? ["renew", ""] : ["--accept-terms", home.ip, ""])
      precondition(argv == args)
    }
    try AutomaticHTTPS.disable(support: root)
    precondition(!home.approved && !moved.changedAddress)
    precondition(LocalServer.validAwayHost("studio.tail123.ts.net"))
    for name in ["foo.ts.net", "a.b.ts.net.attacker", "a.b.ts.net:8430", "a.-b.ts.net", "a.b.ts.net\n"] {
      precondition(!LocalServer.validAwayHost(name))
    }
    precondition(LocalServer.validAutomaticHost("my-mac-1.lancert.dev"))
    for invalid in [
      "mac.local", "lancert.dev", ".lancert.dev", "sub.mac.lancert.dev",
      "-mac.lancert.dev", "mac.lancert.dev:8429", "mac.lancert.dev\n", "mac.lancert.dev.example",
    ] {
      precondition(!LocalServer.validAutomaticHost(invalid))
    }
    print(
      "PASS · Automatic HTTPS consent, private address change, issuer, renewal, disable and host checks"
    )
  }
}
