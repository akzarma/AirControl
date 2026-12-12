# How AirControl works

AirControl consists of a Swift menu bar app and a web remote served from that same Mac. The Mac stays awake and signed in during use. No relay, VPN, terminal access or separate server is required. The phone does not receive a video feed.

## Finding the Mac

The Mac chooses a private IPv4 address on an active Ethernet or Wi-Fi interface, preferring en0. It binds a Network.framework TCP listener to that address on port 8427. It admits clients on the same private subnet and checks the HTTP Host and Origin fields. The local address is checked again every three seconds. Pausing closes the listener and connected streams.

The QR code uses the Mac’s Bonjour hostname, which can survive a change of DHCP address. The iPhone camera opens the local URL directly. The web app doesn't enumerate the network. Networks that isolate clients or suppress multicast can block discovery. Try the address shown in the Mac window when hostname lookup fails. If the address works but pairing doesn't, check the code and the Local Network permission on both devices.

## A pairing

1. Opening the pairing panel makes a one-use 192-bit invitation and a six-digit fallback code. The invitation expires after two minutes, five wrong attempts or closing the panel. The QR fragment contains the host public key and the invitation. The browser removes it from the address bar.
2. The phone creates an X25519 key pair. A request to `/hello` returns the host public key, a random per-launch salt and a monotonic clock reading. The browser checks the QR or saved host identity when available. The numeric code flow relies on trusting the local address on first use.
3. Each side derives separate keys for commands and replies using X25519 and HKDF-SHA256. Messages use ChaCha20-Poly1305 with independent random nonces. The reply authenticates the corresponding command nonce. Clock skew and recently used nonces are checked on the host.
4. A successful invitation stores the browser public key, display name, date and mouse preference on the Mac. The Mac’s private identity and approvals live in a local file with owner-only permissions in the user’s Application Support directory. The browser keeps its own private key, the saved Mac identity, name and tracking speed in local storage. Treat both stores as private. Never publish the pairing QR or a copy of either store.
5. The next visit uses the saved identities and current launch salt. Revoking a browser removes its public key and discards its derived keys. Reinstalling the web app, clearing website data or using another hostname can require fresh pairing.

## Buttons and pointer

| Path | Purpose |
| --- | --- |
| `GET /` | Bundled HTML, with local styles, icons, JavaScript and a standalone manifest. |
| `GET /hello` | Protocol version, public key, launch salt and clock for the next connection. |
| `POST /control` | Pairing, status, media, seeking, volume, brightness, display timer, text, special keys, lock confirmation and removal. |
| `WS /pointer` | Ordered, encrypted pointer and scroll deltas, clicks and liveness probes. |

The web remote opens the pointer socket as soon as the device has mouse access and the Mac reports Accessibility permission. Small movements use lower gain for precision. A faster sweep can cross an external display. Normal pointer samples send immediately, while close bursts are combined. The socket allows up to ten outstanding messages, drops stale movement, and never replays a click after reconnecting. The Mac uses TCP_NODELAY and validates each pointer message before posting a Core Graphics event. It skips the audio and application-state queries on that path.

One finger moves, a tap clicks, and the Mac’s double-click interval groups taps. Two fingers scroll, or tap together for secondary click. A secondary panel holds Return and the arrows. Supported browser and player shortcuts target the foreground app and avoid detected text fields or modal dialogs. macOS media keys control the system player. Core Audio reads the current output device and exposes volume or mute only where supported. A timed IOKit assertion prevents idle display sleep. Lock requires a second tap and a short-lived confirmation from the host.

The phone refreshes state roughly every 2.5 seconds while visible and every 1.15 seconds during playback. This is independent of the pointer stream. When the phone goes to the background it clears outstanding gestures. A locked Mac must be unlocked in person.

## Playback and level controls

[Playback.swift](../Host/Playback.swift) checks the focused window of an allowed player or browser only while a paired client requests state. A background queue looks for a writable, labeled media slider with a finite duration. Two readings must show playback advancing. Generic percentages, stationary sliders and expired readings are discarded. Only position, duration, rate and an opaque identifier reach the remote. Titles and URLs stay off the wire.

[The timeline](../Web/playback.js) interpolates between samples. Dragging previews the destination locally. The Mac rechecks the foreground process, focused window, slider and timing before applying a single seek on release. Some players expose no writable slider or use unsupported labels. A missing timeline leaves the media keys available.

[Brightness.swift](../Host/Brightness.swift) loads the optional private DisplayServices framework at runtime. Support can change in future macOS versions. The host prefers an awake built-in display, then the main display, and accepts 1–100%. The web app coalesces volume and brightness changes and drops pending adjustments on disconnect. A fixed audio or display output gets a short explanation instead of an inactive slider.

## Typing, touch feedback and installation

[The keyboard sheet](../Web/keyboard.js) keeps the draft in memory until the user taps Send or closes it. An encrypted request carries up to 4,096 UTF-8 bytes and an identifier for the selected foreground app. [The Mac](../Host/Keyboard.swift) requires mouse and keyboard access, checks supported apps, focus and protected input, then inserts into a normal editable selection. Compatible single-line fields can receive Unicode events if selection replacement is unsupported. This does not use the clipboard. The host accepts a fixed set of twelve special keys. A new connection never retries a previous submission.

The page suppresses pinch and double-tap zoom while retaining selection and paste in the composer. Direct taps on supported Safari touch controls can provide [WebKit switch feedback](https://webkit.org/blog/15865/webkit-features-in-safari-18-0/). Physical feedback depends on iOS settings and hardware. Browsers with the Vibration API receive sparse 3–7 ms pulses on level changes, separated by at least 115 ms. Safari has no custom slider vibration control. Users can turn off feedback in Trackpad settings.

[The Home Screen guide](../Web/install.js) counts successful actions locally. Polls, motion packets and intermediate drag samples never qualify as separate uses. The animation waits for seven actions and a quiet moment, with a one-week cooldown after dismissal and a permanent opt-out in that browser’s site storage. It stays hidden in standalone mode. The two GitHub links only open on request.

## Trust boundary

Use only on a network you trust. The app serves its own page over HTTP, so the web page itself lacks authenticated delivery. Encryption of the control packets does not protect against an altered client. A party able to replace the page could read local storage or send commands as a paired device. This preview does not provide forward secrecy or separately protected key storage. A paired phone can click anywhere the Mac allows, including outside media apps. Disable **Mouse and keyboard** to restrict a device to the other controls. Pause or quit AirControl before using shared Wi-Fi. Never forward its port to the internet.

## Source map and checks

- [AppModel](../Host/AppModel.swift), [Window](../Host/Window.swift) and [main](../Host/main.swift) own the menu, QR presentation and device preferences.
- [LAN](../Host/LAN.swift), [PointerStream](../Host/PointerStream.swift) and [Pairing](../Host/Pairing.swift) handle local connections, bounded WebSocket records and command routing.
- [Controls](../Host/Controls.swift) translates the supported operations into macOS events.
- [main.js](../Web/main.js), [transport.js](../Web/transport.js) and [trackpad.js](../Web/trackpad.js) implement the web app without a UI framework. The Mac uses native SwiftUI controls with glass buttons on macOS 26 and later. The web remote uses system fonts, CSS materials and original SVG controls.
- [Tests](../Tests/Remote.py) exercises WebKit and Chromium with a loopback host. The measured time runs from browser socket send to receipt of a simulator acknowledgement. It excludes physical touches, Wi-Fi, macOS event handling and display latency.

## Distribution

The package script builds both architectures, bundles the web client and licenses, creates a drag-to-Applications disk image and writes a SHA-256 file. Local builds use an ad hoc signature. For Developer ID distribution set `SIGN_IDENTITY` to an installed Developer ID Application identity and `NOTARY_PROFILE` to the name of a configured notarytool keychain profile. The script signs, submits, staples and validates before computing the checksum. Keep signing material outside the repository.
