# How AirControl works

AirControl consists of a Swift menu bar app and a web remote served from that same Mac. The Mac stays awake and signed in during use. No relay, VPN, terminal access or separate server is required. The phone does not receive a video feed.

## Finding the Mac

The Mac chooses a private IPv4 address on an active Ethernet or Wi-Fi interface, preferring en0. It binds a Network.framework TCP listener to that address on port 8427. Enabling Voice adds a TLS listener on the same address at port 8428. It admits clients on the same private subnet and checks the HTTP Host and Origin fields. The local address is checked again every three seconds. Pausing closes both listeners and connected streams and removes the virtual input.

The [listener](../Host/LAN.swift) advertises `_aircontrol._tcp` with Bonjour. An [NWBrowser](https://developer.apple.com/documentation/network/nwbrowser) on the Mac looks for the same service, filters by active interface, version and local hostname, and drops duplicates and the host itself. The remote asks this Mac for the resulting list. It never scans addresses. The [picker](../Web/macs.js) treats each advertisement as untrusted text. It links only to a single valid `.local` hostname at the fixed remote port and sends no pairing data across origins. The host must be reachable. Guest networks or multicast filtering can hide other Macs.

AirControl registers a separate service name with [DNSServiceRegister](https://developer.apple.com/documentation/dnssd/1804733-dnsserviceregister) on the active interface. The displayed computer name gets an **Air Control** suffix and a six-character identifier derived from the first three bytes of the Mac public key’s SHA-256 digest. This is a display label only. Neither authentication nor address selection uses the abbreviated identifier. Long Bonjour labels shorten the computer portion to keep the suffix inside the 63-byte limit. An explicit service name keeps any Bonjour conflict handling separate from the system’s computer name.

The QR uses the Mac’s Bonjour hostname, which can survive a change of DHCP address. For the regular remote, try the numeric address in the Mac window if name resolution fails. Voice requires the hostname on its certificate.

## A pairing

1. The phone can select a Mac and request access. The owner compares the address shown on both screens and chooses **Allow** or **Decline** on the Mac. There’s one pending request, bound to the requesting key and local address. It clears after 15 seconds without a heartbeat. Approved devices have no inactivity deadline. The optional QR carries the Mac public key and a single-use 192-bit invitation in a fragment. It works while displayed, without a countdown, and is invalidated on use, replacement or closing the panel. The browser strips the fragment.
2. The phone creates an X25519 key pair. It records its own key before requesting access, so an approval survives a dropped reply. A request to `/hello` returns the host public key, a random per-launch salt and a monotonic clock reading. The browser checks the QR or saved host identity when available.
3. Each side derives separate keys for commands and replies using X25519 and HKDF-SHA256. Messages use ChaCha20-Poly1305 with independent random nonces. The reply authenticates the corresponding command nonce. Clock skew and recently used nonces are checked on the host.
4. The Mac stores the public key, name, date and pointer preference on approval. The private Mac identity and approvals live in a local file with owner-only permissions in Application Support. The browser keeps its own key and preferences in local storage. The installed app requests [persistent storage](https://webkit.org/blog/14403/updates-to-storage-policy/) where supported. The browser decides whether to grant it.
5. After a wake or restart the phone reuses its keys with the latest host salt and clock. If the host reports an unknown client, the phone rechecks state without replaying a command or deleting its key. Revocation removes the primary and linked public keys and their cached grants. An explicit Forget deletes the local pairing. Another origin, removed website data or a reinstallation may require approval again.

## Buttons and pointer

| Path | Purpose |
| --- | --- |
| `GET /` | Bundled HTML, with local styles, icons, JavaScript and a standalone manifest. |
| `GET /hello` | Mac name, nearby AirControl hosts, protocol version, public key, launch salt, clock and current asset revision. |
| `POST /control` | Pairing, status, media, seeking, volume, brightness, display timer, text, special keys, lock confirmation and removal. |
| `WS /pointer` | Ordered, encrypted pointer and scroll deltas, clicks and liveness probes. |
| `GET /aircontrol.cer` | Public certificate, only on HTTP while the Mac displays Voice setup or the Voice QR. |
| `GET /voice-ready` | HTTPS availability signal for the Mac’s own setup page. |
| `WSS /voice` | Encrypted Start, audio and Stop records, only on the HTTPS port. |

The web remote opens the pointer socket as soon as the device has mouse access and the Mac reports Accessibility permission. Small movements use lower gain for precision. A faster sweep can cross an external display. Normal pointer samples send immediately, while close bursts are combined. The socket allows up to ten outstanding messages, drops stale movement, and never replays a click after reconnecting. The Mac uses TCP_NODELAY and validates each pointer message before posting a Core Graphics event. It skips the audio and application-state queries on that path.

One finger moves, a tap clicks, and the Mac’s double-click interval groups taps. Two fingers scroll, or tap together for secondary click. A secondary panel holds Return and the arrows. Supported browser and player shortcuts target the foreground app and avoid detected text fields or modal dialogs. macOS media keys control the system player. Core Audio reads the current output device and exposes volume or mute only where supported. A timed IOKit assertion prevents idle display sleep. Lock requires a second tap and a short-lived confirmation from the host.

The phone refreshes state roughly every 2.5 seconds while visible and every 1.15 seconds during playback. This is independent of the pointer stream. When the phone goes to the background it clears outstanding gestures. A locked Mac must be unlocked in person.

## Playback and level controls

[Playback.swift](../Host/Playback.swift) checks the focused window of an allowed player or browser only while a paired client requests state. A background queue looks for a writable, labeled media slider with a finite duration. Two readings must show playback advancing. Generic percentages, stationary sliders and expired readings are discarded. Only position, duration, rate and an opaque identifier reach the remote. Titles and URLs stay off the wire.

[The timeline](../Web/playback.js) interpolates between samples. Dragging previews the destination locally. The Mac rechecks the foreground process, focused window, slider and timing before applying a single seek on release. Some players expose no writable slider or use unsupported labels. A missing timeline leaves the media keys available.

[Brightness.swift](../Host/Brightness.swift) loads the optional private DisplayServices framework at runtime. Support can change in future macOS versions. The host prefers an awake built-in display, then the main display, and accepts 1–100%. A horizontal drag on a level button changes the current value, and tapping opens the full slider. The web app coalesces volume and brightness changes and drops pending adjustments on disconnect. A fixed audio or display output gets a short explanation instead of an inactive slider.

## Typing, touch feedback and installation

[The keyboard sheet](../Web/keyboard.js) keeps the draft in memory until the user taps Send or closes it. An encrypted request carries up to 4,096 UTF-8 bytes and an opaque identifier for the selected process, window and focused element. The phone refreshes this target while the composer is visible, including when it opens before the user clicks a field. [The Mac](../Host/Keyboard.swift) requires mouse and keyboard access, checks the foreground window, focus and protected input, then inserts into a normal editable selection. Compatible single-line fields can receive Unicode events if selection replacement is unsupported. This does not use the clipboard. The collapsed Special keys section offers twelve navigation and editing keys plus six named Command shortcuts. Copy and Paste act on the Mac clipboard. Its contents stay on the Mac. AirControl excludes detected protected content, modal dialogs and selected sensitive apps and terminals. Accessibility metadata varies by app. Always check the destination before sending. A new connection never retries a previous submission.

The page suppresses pinch and double-tap zoom while retaining selection and paste in the composer. Direct taps on supported Safari touch controls can provide [WebKit switch feedback](https://webkit.org/blog/15865/webkit-features-in-safari-18-0/). Physical feedback depends on iOS settings and hardware. Browsers with the Vibration API receive sparse 3–7 ms pulses on level changes, separated by at least 115 ms. Safari has no custom slider vibration control. Users can turn off feedback in Trackpad settings.

[The Home Screen guide](../Web/install.js) counts successful actions locally. Polls, motion packets and intermediate drag samples never qualify as separate uses. The animation waits for seven actions and a quiet moment, with a one-week cooldown after dismissal and a permanent opt-out in that browser’s site storage. It stays hidden in standalone mode. The two GitHub links only open on request.

## Launch and updates

[Launch.swift](../Design/Launch.swift) draws monochrome startup images at common iPhone and iPad sizes in both orientations. A matching inline SVG and hash-authorized style are available before the main bundle arrives. Standalone mode uses an opaque header, normal iOS status bar and fixed root layout. The keyboard sheet adapts to the visual viewport. The dock stays inside the measured layout viewport. When iOS already reserves a strip equal to the top safe area, the remote reduces redundant bottom padding without enlarging the application.

[Site.mjs](../Design/Site.mjs) hashes the built UI into a revision. The HTML shell uses ETag revalidation on every navigation. Only matching versioned static resources are immutable, with a one-year cache lifetime. API replies and the setup certificate use no-store. On connection, [startup.js](../Web/startup.js) prefetches the worklet, icons, manifest and matching launch image. When a new host revision is detected, it also fetches the new CSS and JavaScript in the background, leaving the current page and unsent drafts in place. Reloading requests the current HTML. Browsers can evict cached resources. The remote still needs the Mac to load and operate. Both addresses work without a service worker.

Standalone display mode, the iOS standalone flag, an installation event or the manifest’s Home Screen launch URL suppress the installation guide. The remote remembers this in the current site’s storage. Safari and a Home Screen app can have independent data stores.

## Optional voice path

[Voice Setup](../Host/VoiceSetup.swift) creates an HTTPS origin for [browser microphone capture](https://developer.mozilla.org/en-US/docs/Web/API/MediaDevices/getUserMedia) on macOS 15+. The Mac uses the system OpenSSL command to issue a single server certificate for its Bonjour name. [VoiceIdentity](../Host/VoiceIdentity.swift) discards the local CA signing key. The Mac keeps the public CA and leaf identity in an owner-only file in its application support directory. Its PKCS#12 password lives alongside the archive. Treat the whole file as private. No signing material ships in a download.

With Voice enabled, a single QR starts on the local setup page. A TLS check to `/voice-ready` returns only a constant to the Mac’s own HTTP origins. Trusted devices proceed to HTTPS. Other devices see the optional certificate step and a remote-only button. The Mac offers the public certificate only while the Voice sheet or active pairing code is visible.

Safari and Home Screen apps have separate local storage. On HTTPS, `prepareInstall` accepts a valid QR or an existing authorization. The Mac records a digest of a single-use installation ticket with the approved device and sends a Secure, HttpOnly, SameSite=Strict cookie. [WebKit copies cookies on installation](https://webkit.org/blog/14787/webkit-features-in-safari-17-2/). The app creates its own key and consumes the ticket. The Mac saves both public keys under one device. They share permissions and revocation. A host restart, a closed QR panel or time spent in Safari no longer cancels the staged handoff. The cookie’s storage lifetime only affects an unclaimed installation. A saved app reconnects without cookies, and the private keys stay in their respective stores.

The initial certificate is public and delivered over HTTP. Check all 32 fingerprint bytes on the iPhone against the Mac before installing or trusting it. Enabling trust affects the iPhone system-wide. [Apple describes this step](https://support.apple.com/en-us/102390). A certificate warning, mismatch or unexpected profile is a reason to stop. The server certificate lasts 364 days. A changed hostname or expired certificate needs a new setup. Remove the old iPhone profile manually. The phone pairs the secure address separately.

1. The trackpad shortcut or a tap in the [mic sheet](../Web/voice.js) starts microphone permission, an interactive Web Audio context and a check of the selected field. The [AudioWorklet](../Web/mic-worklet.js) averages input into 24 kHz mono, 16-bit PCM. Each 10 ms frame carries 240 samples. It never plays the input through the phone speaker.
2. A dedicated secure WebSocket carries the same authenticated envelopes used by the remote, with a six-message client limit. The Mac ties the owner to the paired client, its mouse and keyboard grant, the socket and the selected field. One stream can hold the shortcut at a time.
3. [VoiceBridge](../Host/VoiceBridge.swift) starts a muted Core Audio tap scoped to AirControl’s own process and feeds a public aggregate input named **AirControl Mic (Virtual)**. [Apple’s process tap API](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) avoids a separately installed driver. AirControl leaves the default input alone. Applications with access to this virtual input can receive its audio while the stream is active.
4. [FlowInput](../Host/FlowInput.swift) reads the checkmark from **Dictation → Microphone** in Flow’s macOS accessibility menu. It matches AirControl’s unique input label, saves the previous choice in memory, selects the input and waits for confirmation before pressing Fn. Ambiguous choices or an unavailable menu stop automatic routing. The phone offers [manual selection](https://docs.wisprflow.ai/articles/8884408990) as a fallback. The device must be chosen explicitly for that path. On normal release or interruption, the adapter reopens the menu hierarchy and restores only if AirControl still owns the selection. It respects a user change and retries delayed menu updates. Removal of the previous device, a crash, an unsupported language or a changed Flow menu can require a manual correction.
5. The phone sends silence until Core Audio reports an input reader. The first live acknowledgment turns the control red. The reader signal cannot identify an application or verify the transcript. If a different mic is selected, Flow can hear that mic when Fn starts.
6. The Mac limits scheduled audio to three blocks. A missing reader at startup times out after two seconds. Focus changes, revoked permission, input loss, a missing heartbeat, a closed socket or a two-minute deadline stop the session and release Fn. Normal Stop allows the last queued blocks to drain. The phone stops its tracks on exit. Keep the field focused until Flow finishes pasting.

A live session watches both frame delivery and Mac acknowledgments. The phone checks every 150 ms for a stall longer than 850 ms. Pauses in speech still produce valid frames. On an interruption or the phone’s 117-second cutoff, AirControl disconnects the mic before [playing two descending notes](../Web/voice-alert.js). The same incident can trigger a vibration pattern on [supported browsers](https://caniuse.com/vibration). A retry cancels any remaining tone. Explicit Stop, dismissal and setup failures stay quiet.

If the page is hidden or [Web Audio is suspended](https://developer.mozilla.org/en-US/docs/Web/API/BaseAudioContext/state), the phone requests a Mac system alert in the authenticated end message. Only the current owner of a live session can request it. The Mac also checks for a stalled live stream after 1.25 seconds in case the phone freezes. Audio routing, mute settings and losing both connections can prevent an audible warning. No dictation restarts automatically.

Voice sheet edits recheck the field. Clear All requires a short-lived confirmation bound to a paired phone and target. The Mac clears the confirmed editable element directly through Accessibility. Paste Last Dictation invokes [Flow’s default shortcut](https://docs.wisprflow.ai/articles/7971211038-Fix-text-not-pasting-after-dictation). It does not read the clipboard or request the transcript. Return sends a separate key.

AirControl stores no live audio or transcript. Flow performs transcription under its own settings and may use the network. No Wispr service or API is embedded. The optional [local check](../Host/VoiceCheck.swift) synthesizes one fixed phrase with macOS speech, discards the temporary sample file and exercises the real adapter from an empty test field. It requires a separate user action and can create a real Flow history entry.

For another push-to-talk app, implement `DictationProvider` with input preparation, readiness, running, press and release behavior, then select that adapter at bridge construction and supply its setup instructions. `MicrophoneSink` is independent of the shortcut. Only the Wispr Flow adapter ships in this version.

## Trust boundary

Use only on a network you trust. The regular address serves its page over HTTP, so the web page itself lacks authenticated delivery. Encryption of the control packets does not protect against an altered client. A party able to replace the page could read local storage or send commands as a paired device. This preview does not provide forward secrecy or separately protected key storage. A paired phone can click anywhere the Mac allows, including outside media apps. Disable **Mouse and keyboard** to restrict a device to the other controls. Pause or quit AirControl before using shared Wi-Fi. Never forward either port to the internet.

## Source map and checks

- [AppModel](../Host/AppModel.swift), [Window](../Host/Window.swift) and [main](../Host/main.swift) own the menu, QR presentation and device preferences.
- [LAN](../Host/LAN.swift), [PointerStream](../Host/PointerStream.swift) and [Pairing](../Host/Pairing.swift) handle local connections, bounded WebSocket records and command routing.
- [Controls](../Host/Controls.swift) translates the supported operations into macOS events.
- [main.js](../Web/main.js), [transport.js](../Web/transport.js) and [trackpad.js](../Web/trackpad.js) implement the web app without a UI framework. The Mac uses native SwiftUI controls with glass buttons on macOS 26 and later. The web remote uses system fonts, CSS materials and original SVG controls.
- [Tests](../Tests/Remote.py) exercises WebKit and Chromium with a loopback host. The measured time runs from browser socket send to receipt of a simulator acknowledgement. It excludes physical touches, Wi-Fi, macOS event handling and display latency.

- [Connection tests](../Tests/Connections.py) run on a private loopback fixture. WebKit and Chromium check the Home Screen handoff, shared permissions, repeated host restarts, forget and recovery from a lost approval response.
- [Interruption tests](../Tests/Interruptions.py) use an in-memory receiver and a silent stream. They measure the warning locally without sending it to the speakers. Set `VOICE_FULL_LIMIT=1` when running `bash Tests/voice.sh --interruptions` to exercise the full duration in WebKit.
- [Voice tests](../Tests/Voice.py) drive the worklet with 20 synthetic tone pulses and check arrival timestamps in a separate [receiver](../Tests/Receiver.swift) restricted to the disposable test input. They check the generated certificate, pairing, close, Stop and a missing reader. No physical mic or real dictation shortcut is used. Measurements include the synthetic Web Audio source and local audio stack. They exclude real Wi-Fi, device capture and Flow processing.

## Distribution

The package script builds both architectures, bundles the web client and licenses, creates a drag-to-Applications disk image and writes a SHA-256 file. Local builds use an ad hoc signature. For Developer ID distribution set `SIGN_IDENTITY` to an installed Developer ID Application identity and `NOTARY_PROFILE` to the name of a configured notarytool keychain profile. The script signs, submits, staples and validates before computing the checksum. Keep signing material outside the repository.
