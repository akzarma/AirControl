#if AIRCONTROL_TEST
import Cocoa
import WebKit
import dnssd

// Real Apple WebKit with an isolated origin and ephemeral pairing store.
// The bootstrap listener is loopback-only and goes away before recovery.
// No live mouse, display, microphone, Apple account or VPN is used.
@main final class WiFiHost: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
  var root: SecCertificate!
  var hostname = "wifi-" + UUID().uuidString.lowercased() + ".local"
  var registration: DNSServiceRef?
  var fixture: LocalServer!
  let route = WiFiRoute()
  var session: Pairing!
  var browser: WKWebView!
  let folder = URL(fileURLWithPath: CommandLine.arguments[1])
  let mac = LAN.current()!
  var web: URL { folder.appendingPathComponent("Site") }
  var helper: URL { URL(fileURLWithPath: CommandLine.arguments[2]) }
  var clicks = 0
  var volume = 47
  var window: NSWindow!

  static func main() throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let test = WiFiHost()
    try test.start()
    DispatchQueue.main.asyncAfter(deadline: .now()+44) { print("FAIL · timed out"); exit(1) }
    withExtendedLifetime(test) { NSApp.run() }
  }
  func startLocal() {
    route.maintain(mac, session, web, folder.appendingPathComponent("TestMac"), helper: helper) { [hostname] in
      ["https://" + hostname + ":8428"]
    }
  }
  func start() throws {
    let address = LAN(ip: "127.0.0.1", mask: 0xff000000, interface: "lo0", host: hostname)
    var a = in_addr(), record: DNSRecordRef?
    precondition(inet_pton(AF_INET, address.ip, &a) == 1)
    precondition(DNSServiceCreateConnection(&registration) == 0)
    precondition(DNSServiceRegisterRecord(registration!, &record, DNSServiceFlags(kDNSServiceFlagsUnique),
      UInt32.max, hostname + ".", UInt16(kDNSServiceType_A), UInt16(kDNSServiceClass_IN), 4,
      &a, 10, { _,_,_,_,_ in }, nil) == 0)
    precondition(DNSServiceSetDispatchQueue(registration!, .main) == 0)
    session = try Pairing(folder: folder.appendingPathComponent("TestMac"))
    session.computerName = "Test Mac"
    session.state = { [self] in
      ["name":session.displayName, "permission":true,"locked":false,"volume":volume,
        "brightness":61,"awake":0,"awayState":"off"]
    }
    session.perform = { [self] message in if message.op == "click" { clicks += 1 }; return nil }
    session.voice = { _,_,_ in ["ok":true] }
    session.screenFrame = { _, _, _, _ in Data([255,216,255,217]) }
    let identity = try VoiceIdentity(host: hostname, folder: folder)
    root = SecCertificateCreateWithData(nil, identity.certificate as CFData)
    fixture = try LocalServer(lan: address, port: 8428, web: web, engine: session, identity: identity.identity)
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.add(self, name: "test")
    browser = WKWebView(frame: NSRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
    browser.navigationDelegate = self
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 2, height: 2), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.ignoresMouseEvents = true
    window.contentView?.addSubview(browser)
    window.orderBack(nil)
    startLocal()
    fixture.start { [self] issue in
      precondition(issue == nil)
      waitForWiFi { [self] in
        print("Starting real WebKit test")
        browser.load(URLRequest(url:URL(string:"https://" + hostname + ":8428/?home=1")!))
      }
    }
  }
  func waitForWiFi(_ then: @escaping ()->Void) {
    if session.wifiRoute != nil { then();return }
    DispatchQueue.main.asyncAfter(deadline: .now()+0.15) { [self] in waitForWiFi(then) }
  }
  func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
    // The fixture CA is scoped to this challenge only.
    if challenge.protectionSpace.host == hostname, let trust = challenge.protectionSpace.serverTrust,
       SecTrustSetAnchorCertificates(trust, [root!] as CFArray) == errSecSuccess,
       SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess, SecTrustEvaluateWithError(trust,nil) {
      completionHandler(.useCredential,URLCredential(trust:trust))
    } else { completionHandler(.cancelAuthenticationChallenge,nil) }
  }
  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error) { print(error.localizedDescription);exit(1) }
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let msg = message.body as? String else { exit(1) }
    print(msg);fflush(stdout)
    if msg == "disconnect" {
      fixture.stop()
      browser.evaluateJavaScript("window.next()")
    }
    if msg == "restart" || msg == "handoff" {
      if msg == "handoff" { volume = 68 }
      route.stop()
      DispatchQueue.main.asyncAfter(deadline: .now()+0.7) { [self] in
        startLocal()
        waitForWiFi { [self] in browser.evaluateJavaScript("window.next()") }
      }
    }
    if msg.hasPrefix("FAIL") { route.stop(); exit(1) }
    if msg == "complete" {
      precondition(clicks == 1 && session.phones.count == 1)
      route.stop()
      print("PASS · one saved Mac, one click, no second approval or VPN")
      exit(0)
    }
  }
}
#endif
