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
    try home.enable()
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
    try home.disable()
    precondition(!home.approved && !moved.changedAddress)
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
