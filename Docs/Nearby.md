# How nearby Apple devices connect offline

Two devices can be connected to each other even when neither is connected to a router. **Discovery** finds the other device. **Transport** carries the data. **Pairing** decides whether to trust it. A change of Wi-Fi address can break the transport while the pairing is still valid.

## What Apple documents

- **AirDrop** signals nearby devices over Bluetooth Low Energy. The devices can then communicate directly over Wi-Fi and protect the transfer with TLS. This local path works without internet access or a wireless access point. [Apple Platform Security](https://support.apple.com/nl-nl/guide/security-pdf/sec2261183f4/web)
- **AirPlay** can find an Apple TV through Bonjour, a Bluetooth announcement of its IP address, or peer-to-peer discovery. The IP announcement still needs a route to that address. In peer-to-peer mode, compatible devices can establish a temporary Wi-Fi network of their own. Streaming content from an online service can still require internet access. [Apple Platform Deployment](https://support.apple.com/en-gb/guide/deployment/-dep9151c4ace/web)

## What AirControl can use

Apple’s [Network framework](https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api) lets native apps opt into Apple peer-to-peer Wi-Fi using [`includePeerToPeer`](https://developer.apple.com/documentation/network/nwparameters/includepeertopeer). A native iPhone app can browse for a specific AirControl service with [`NWBrowser`](https://developer.apple.com/documentation/network/nwbrowser). The Mac must advertise that service and accept connections. Both apps still need to verify the saved identity before sending controls. Apple leaves the underlying radio protocol undocumented for third parties.

**Home Screen limitation.** The Apple APIs reviewed here expose no Safari JavaScript equivalent for starting that peer-to-peer link. A cached web remote can reopen its interface and retry known addresses. If every address is unreachable, the cached interface alone cannot discover the Mac’s new address. See Apple’s [local network privacy guidance](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy) for the distinction between web requests and native Bonjour browsing.

## Same Wi-Fi in the Home Screen app

The web remote can resolve a **known** local name without browsing for devices. Starting in 0.12.0, an authenticated state reply gives the installed remote a stable AirControl name ending in `.local`, a second name from macOS and public fingerprints for future short-lived certificates. The app remembers these alongside the existing pairing. A new IP address doesn’t change the pairing or move the Home Screen app to another origin.

1. After a network change the Mac rebinds the local service and advertises the same AirControl name at its current private IPv4 address. The Mac’s system name stays unchanged.
2. On [Safari 26.4 or newer](https://webkit.org/blog/17862/webkit-features-for-safari-26-4/), the installed HTTPS app tries that name over WebTransport on UDP 8431. [Certificate hashes](https://www.w3.org/TR/webtransport/#certificate-hashes) let the browser check the local endpoint without installing a certificate in iOS. The Mac renews its transport certificate every 12 days. The phone refreshes its rolling set of fingerprints in the background.
3. The helper binds to the active LAN address and accepts traffic from the local subnet. It passes only the supported request and stream types to the app over loopback. The Mac checks the installation origin and the saved device key. Automatic enrollment is unavailable on this transport.
4. The remote verifies the saved Mac identity, reads authenticated state and tests the pointer when permitted. It can also use saved HTTPS addresses and an available Tailscale connection. Only read-only requests race. The app never replays interrupted input.

An already cached remote can use this local path without public DNS, internet or a VPN. The devices must be able to reach each other. Some guest networks block multicast DNS, local UDP or all traffic between guests. Older browsers retain the previous HTTPS routes. An older installation that has never received this update still needs one working original or previously saved route. When no route is available the remote keeps the saved pairing and retries.

Run `(cd Tools/WiFi && CGO_ENABLED=0 go test ./...)` for certificate rotation, restart and network scope. With UDP 8431 available, `bash Tests/wifi.sh` uses an isolated Apple WebKit view, temporary credentials and a synthetic Mac. It closes the original HTTPS address, checks a mismatched fingerprint, then exercises local control, simulated voice and screen data, an update download and foreground recovery. It does not connect to Tailscale or change the system trust store.

## Evidence from the Mac

REA inspected the `arm64e` Mach-O load commands of four installed components. Each row lists selected framework dependencies and its original `inspect_macho` evidence ID.

| Component | Observed framework links | Evidence ID |
| --- | --- | --- |
| AirDropUI | Sharing, SharingUI, SharingCore | `ev_2f24be2b677af4a4ea861c6490310210017ead8cfcc2601658dd6d2e15987b33` |
| sharingd | CoreBluetooth, Network, WiFiPeerToPeer | `ev_591b0d34444c8e621668d31eb3b506012d30da9f5db70ecd1f4a751aea8058d1` |
| AirPlayUIAgent | AirPlaySupport, Sharing | `ev_f4a30c7d9c9501417cb30174fc8f6fc57f81a80d8e0439c56224f8c7787d6c52` |
| AirPlayXPCHelper | AirPlaySender, AirPlaySupport, WiFiPeerToPeer | `ev_db6507c0380643715986b07344aea91197e8c436c75c7eacef4f39b67bd2f268` |

These static observations agree with Apple’s description. They cannot establish which radio path a particular transfer used. Verifying a router-free AirControl connection requires a physical iPhone and Mac with their radios enabled, no shared access point, and no VPN route. The test should include leaving range, returning, and reconnecting to the saved Mac.

## AirControl Nearby

AirControl 0.11.0 includes an optional native iPhone client in [the Xcode project](../iPhone/AirControlNearby.xcodeproj). It uses Apple’s public peer-to-peer networking APIs and speaks AirControl’s own protocol. It can control a nearby Mac running AirControl. AirDrop recipients and AirPlay receivers do not appear in the list.

1. On the Mac, open AirControl and check **… → Nearby over peer-to-peer Wi-Fi**. Leave Wi-Fi and Bluetooth on for both devices.
2. To build the iPhone app, run `npm ci` in the repository root. Open `iPhone/AirControlNearby.xcodeproj`, select a signing team and run **AirControlNearby** on an iPhone with iOS 17 or later.
3. Allow Local Network access. Choose the Mac once and match the code on both screens before approving it on the Mac. This step applies even when automatic LAN connections are enabled, since a nearby radio can be outside your network.
4. On later launches, the app looks for the saved Mac automatically. The native app and the Home Screen web app have separate storage. Keep the existing web app for Wispr Flow, Away from Home and Unlock Mac. The native app supports trackpad, typing, playback, volume, brightness, Screen View and locking.

### Reconnection

The Mac advertises `_airnear._tcp` using Bonjour. The iPhone browses for that service while in the foreground. Both sides opt into peer-to-peer Wi-Fi. The operating system chooses an interface, so a working connection on a shared LAN alone cannot prove that the direct radio path works.

The iPhone remembers the Mac’s full public key and resolves its current Bonjour endpoint. It checks the identity again during the handshake and requires an authenticated response. A new endpoint can replace an old one. A different Mac with the same display name cannot. The app retries the handshake after an interruption and discards pending input so a tap or keystroke cannot run twice.

### Verification

- `node Tests/Roaming.mjs` exercises web remote route selection with simulated address changes and mismatched identities.
- `bash Tests/nearby.sh` creates a disposable iPhone simulator and a test Mac service on loopback. It checks first approval, a dropped foreground connection and relaunch on a different port. It leaves the Mac’s actual pairing list alone.
- On hardware, keep the Mac awake, disconnect the two devices from shared Wi-Fi without turning off their radios, and disconnect any VPN path. Check discovery, approval, a trackpad tap, leaving and returning to range, and relaunch. Repeat with internet access unavailable. The simulator cannot verify that radio path.
