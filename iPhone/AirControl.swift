import SwiftUI
import WebKit

@main struct AirControlNearbyApp: App {
  @StateObject private var nearby = NearbyClient()
  @Environment(\.scenePhase) private var phase
  var body: some Scene {
    WindowGroup {
      Group {
        if let id = nearby.selected {
          Remote(client: nearby, mac: id).id(id).ignoresSafeArea()
        } else {
          NavigationStack {
            List {
              Section {
                ForEach(nearby.macs) { mac in
                  Button { nearby.select(mac.id) } label: {
                    HStack(spacing: 15) {
                      Image(systemName: "laptopcomputer").font(.title2)
                      VStack(alignment: .leading, spacing: 3) {
                        let label = mac.name.components(separatedBy: " · Air Control ")
                        Text(label.first ?? "Mac").font(.headline)
                        Text(label.count == 2 ? "Air Control " + label[1] : "Nearby")
                          .foregroundStyle(.secondary).font(.subheadline)
                      }
                      Spacer()
                      Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }.padding(.vertical, 6).contentShape(Rectangle())
                  }.tint(.primary)
                }
                if nearby.macs.isEmpty {
                  HStack(spacing: 14) {
                    ProgressView()
                    Text(nearby.issue ?? "Looking for Macs…").foregroundStyle(.secondary)
                  }.padding(.vertical, 8)
                }
              } header: {
                Label("Nearby Macs", systemImage: "antenna.radiowaves.left.and.right")
              } footer: {
                Text("Open AirControl on your Mac. Keep Bluetooth and Wi-Fi on. You don’t need a shared network.")
              }
            }.navigationTitle("AirControl")
          }
        }
      }
      .preferredColorScheme(.dark)
      .onAppear { nearby.resume() }
      .onChange(of: phase) { _, next in
        if next == .active { nearby.resume() }
        if next == .background { nearby.pause() }
      }
    }
  }
}

private struct Remote: UIViewRepresentable {
  let client: NearbyClient
  let mac: String
  func makeCoordinator() -> Bridge { Bridge(client, mac) }
  func makeUIView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.userContentController.addScriptMessageHandler(context.coordinator, contentWorld: .page, name: "airNearby")
    precondition(NearbyClient.validID(mac))
    config.userContentController.addUserScript(WKUserScript(
      source: "window.airNearbyID = '\(mac)'", injectionTime: .atDocumentStart, forMainFrameOnly: true))
    let web = WKWebView(frame: .zero, configuration: config)
    web.navigationDelegate = context.coordinator
    web.isOpaque = false
    web.backgroundColor = .black
    web.scrollView.contentInsetAdjustmentBehavior = .never
    web.scrollView.bounces = false
    web.allowsLinkPreview = false
    let index = context.coordinator.index
    web.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
    return web
  }
  func updateUIView(_ web: WKWebView, context: Context) {}
  static func dismantleUIView(_ web: WKWebView, coordinator: Bridge) {
    web.configuration.userContentController.removeScriptMessageHandler(forName: "airNearby", contentWorld: .page)
    web.stopLoading()
  }

  // Only bundled code can invoke the native transport. Do not load any
  // remote website into this view, even if a discovered Mac advertises it.
  final class Bridge: NSObject, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    let client: NearbyClient
    let mac: String
    let index = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "Site")!
    init(_ client: NearbyClient, _ mac: String) { self.client = client; self.mac = mac }
    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
      if let url = action.request.url, url.isFileURL, url.path == index.path, action.targetFrame?.isMainFrame == true {
        decisionHandler(.allow)
      } else {
        decisionHandler(.cancel)
        if action.navigationType == .linkActivated, let url = action.request.url,
          url.scheme == "https", url.host == "github.com" { UIApplication.shared.open(url) }
      }
    }
    func webViewWebContentProcessDidTerminate(_ web: WKWebView) {
      web.loadFileURL(index, allowingReadAccessTo: index.deletingLastPathComponent())
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage,
      replyHandler: @escaping (Any?, String?) -> Void) {
      guard message.frameInfo.isMainFrame, let page = message.webView?.url,
            page.isFileURL, page.path == index.path, client.selected == mac,
            let fields = message.body as? [String: Any] else { return replyHandler(nil, "Unavailable") }
      if let action = fields["action"] as? String {
        if action == "remember" { client.remember(mac) }
        if action == "forget" { client.forget(mac) }
        if action == "choose" { client.select(nil) }
        return replyHandler(true, nil)
      }
      guard let n = fields["kind"] as? Int, let code = UInt8(exactly: n),
            let kind = NearbyLink.Kind(rawValue: code), let body = fields["body"] as? String
      else { return replyHandler(nil, "Invalid record") }
      client.request(kind, Data(body.utf8), mac: mac) { result in
        guard let result else { return replyHandler(nil, "Mac unavailable") }
        replyHandler(result.base64EncodedString(), nil)
      }
    }
  }
}
