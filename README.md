<p align="center"><img src="Web/icon-180.png" width="80" alt=""></p>
<h1 align="center">AirControl</h1>
<p align="center">An iPhone trackpad, keyboard and movie remote for your Mac, at home or away.</p>
<p align="center"><strong><a href="https://github.com/akzarma/AirControl/releases/latest/download/AirControl.dmg">Download for Mac</a></strong> · <a href="https://github.com/akzarma/AirControl/releases/latest">Release notes and checksum</a></p>
<p align="center">macOS 14+ · Apple silicon and Intel · iPhone with Safari · Wi-Fi or Tailscale</p>

<p align="center">
  <img src="Docs/Portrait.png" width="275" alt="The iPhone remote with Screen View beside Keyboard">
  &nbsp;
  <img src="Docs/Devices.png" width="470" alt="The Mac menu bar window showing a saved iPhone and its mouse and keyboard permission">
</p>

## Start watching

1. **On your Mac**, open [AirControl.dmg](https://github.com/akzarma/AirControl/releases/latest/download/AirControl.dmg), drag AirControl to Applications and open it. Look for the remote icon in the menu bar.
2. **Allow controls** using Enable in the Mac window. macOS asks for Accessibility so AirControl can move the pointer, insert text and send media shortcuts. Allow Local Network access if asked.
3. **On your iPhone**, join the same trusted Wi-Fi as your Mac. For access over cellular or another network, you can also [set up Away](#away-from-home). For dictation, [enable Voice first](#voice-with-wispr-flow). Scan the QR with Camera or open the address in Safari and tap your Mac in **Nearby Macs**.
4. **For one-tap access**, choose Share → Add to Home Screen in Safari. Turn on Open as Web App when offered. Saved devices reconnect automatically. There’s no PIN or inactivity deadline.

> **Use a trusted network.** With **Auto-connect nearby devices** on by default, anyone on your local network can join while the Mac is unlocked, control it and view the screen once macOS allows recording. A paired device can also request sign-in later, which requires your Mac password. Turn off auto-connect to review new requests. Remove saved devices you no longer trust.

> **First launch** · The preview is ad hoc signed and has no Apple notarization. macOS may block it. Check the download source and checksum. If you trust the app, follow [Apple’s first-open instructions](https://support.apple.com/en-us/102445) under System Settings → Privacy & Security → Open Anyway. You can also [build from source](#build-from-source).

## From the couch

| Action | Gesture or control |
| --- | --- |
| Move the pointer | Slide one finger. Adjust tracking speed with the sliders button. |
| Click, double-click or right-click | Tap once, twice or with two fingers. |
| Scroll | Slide two fingers vertically or horizontally. |
| Play or pause | Keep the player in front. Pause appears when AirControl detects playback. A paused track can show a single Resume button beside the quick controls. If a site ignores media keys, click the video and choose **… → Send Space bar**. |
| Change tracks or seek | Previous and Next appear when the player exposes those controls. Tap or drag the timeline to seek during playback. When media stops, the trackpad expands. |
| Adjust volume | Swipe **Volume** left or right, or tap for the full slider. Tap the left speaker to mute or unmute. Fixed HDMI outputs need the TV remote. |
| Adjust brightness | Swipe **Brightness** left or right, or tap for the full 0–100% slider. The MacBook display takes priority when connected to a TV. Other monitors may need their own controls. |
| Type or paste | Open **Keyboard**, type or paste, check the active Mac app and tap Send. Expand **Special keys** for editing and navigation. macOS prompts that require local keyboard input show a message in AirControl. |
| Dictate into a Mac field | Set up [Voice with Wispr Flow](#voice-with-wispr-flow), then tap the mic in the trackpad corner. |
| Talk to ChatGPT across Mac apps | Tap [Skydive mic](#skydive-mic) beside the keyboard or the waveform in Screen View. |
| Adjust feedback | Open **… → Trackpad settings → Haptic feedback**. Direct taps can tick on supported phones. iOS controls the strength. |
| Navigate a player | Select **Arrows** to reveal the directional pad and Return. Hold an arrow to repeat. Back sends Escape. |
| Screen View | Tap the display icon beside **Keyboard** to see your Mac in landscape. Swipe to move the pointer. |
| Full screen | Toggle the active supported app’s window with Control-Command-F. |
| Stay awake | Keep the display on for 30 minutes, 1 hour, 2 hours or 3 hours. |
| Lock | Tap the lock button and confirm. |
| Unlock Mac | Enter your Mac password on your phone and press Return to sign in through Apple Screen Sharing. |

<p align="center"><img src="Docs/Landscape.png" width="820" alt="Landscape layout with a side rail, trackpad and playback controls"></p>

## Unlock Mac

<p align="center">
  <img src="Docs/Unlock.png" width="215" alt="AirControl showing the Unlock Mac button">
  <img src="Docs/SignIn.png" width="215" alt="Unlock Mac sheet with a single Mac password field and an Unlock button">
  <img src="Docs/FinishSignIn.png" width="215" alt="Finish on Lock Screen appears when macOS still requires sign-in">
</p>

1. On the Mac, open **System Settings → General → Sharing → Screen Sharing**. Choose **Only these users**, add just your account and turn on Screen Sharing. Leave public requests and the separate VNC password disabled. [Apple’s setup guide](https://support.apple.com/guide/mac-help/mh11848/mac) explains the access list.
2. While the Mac is unlocked, connect the phone using the secure AirControl web app. New pairings have **Unlock Mac** on by default. For an older pairing, enable it under **Devices** or use **… → Enable Unlock Mac for Saved Devices** on the Mac. Both options require local approval.
3. When the Mac locks, tap **Unlock Mac** on the phone. Enter your Mac password and tap **Unlock** to connect to [Apple Screen Sharing](https://support.apple.com/guide/mac-help/mh14066/mac). AirControl fills in the account name.
4. If **Finish on Lock Screen** appears, macOS still requires a separate sign-in. Tap that button, then tap the Mac password field in the preview. Type your password again with the phone keyboard and press **Return**. AirControl returns to the trackpad once the Mac confirms it is unlocked.

AirControl never saves your password or copies it to the clipboard. Your phone may offer to save it separately. Turning off **Unlock Mac**, **Mouse and keyboard** or **Screen View** for a device revokes its sign-in access. Apple’s Screen Sharing service stays reachable on your network until you turn it off in System Settings.

After you unlock, the preview and keyboard close and the regular remote comes back. **Screen Sharing active** under the Mac’s name means you’re connected. There’s nothing else to press.

Keep AirControl open. Switching apps, locking your phone or losing the connection can disconnect Screen Sharing and lock the Mac again. In **… → Screen Sharing**, turn on **Keep iPhone awake** to prevent the phone from dimming during remote use. AirControl remembers this choice on the phone. The switch appears on supported browsers and iOS can decline the request.

To disconnect deliberately, choose **… → Screen Sharing → Disconnect Screen Sharing** on the phone or **… → Disconnect Apple Screen Sharing** on the Mac. Choose **Keep connected** to return to the remote.

This feature is experimental. The Mac needs an active user session with AirControl running. It cannot unlock FileVault at startup or turn on a powered-off Mac.

## Away from Home

<p align="center"><img src="Docs/Away.png" width="250" alt="An AirControl connection check showing Ready anywhere"></p>

1. Open **… → Away from Home** on a connected iPhone. Tap **Open on Mac**. You can also click **Away** on the Mac.
2. Use your Mac’s existing Tailscale connection or sign in with the built-in client. Only devices owned by the same Tailscale account can use this route. [MagicDNS and HTTPS](https://tailscale.com/docs/how-to/set-up-https-certificates) must be enabled. The certificate name is public.
3. [Connect Tailscale on iPhone](https://tailscale.com/docs/install/ios) with that account. Return to AirControl and tap **Check Again**. **Ready anywhere** means the phone received an encrypted reply through Tailscale.
4. Before leaving, switch off Wi-Fi on the iPhone and try a tap over cellular. Keep the Mac awake and AirControl running. [VPN On Demand](https://tailscale.com/docs/features/client/ios-vpn-on-demand) can connect Tailscale automatically.

**One icon for both networks.** After Away connects, choose **Add Device → Tailscale** on the Mac. With Tailscale connected on the iPhone, scan once and choose **Share → Add to Home Screen** in Safari. Leave **Open as Web App** on. If you already have a saved, working HTTPS remote, keep it. AirControl can learn the private route from the paired Mac.

**On the same Wi-Fi**, a saved HTTPS remote on [Safari 26.4 or newer](https://webkit.org/blog/17862/webkit-features-for-safari-26-4/) can find the Mac by its own Bonjour name after the IP address changes. AirControl 0.12.0 and later save this route on the first successful connection. A cached remote can then reconnect and receive updates locally with Tailscale off. No iPhone certificate profile is needed for this route. [How local recovery works](Docs/Nearby.md#same-wi-fi-in-the-home-screen-app)

**When Wi-Fi drops**, AirControl retries automatically. If the phone and Mac are on separate networks, the private connection needs Tailscale running on both sides. The remote checks for local Wi-Fi again when you return. A guest network that isolates devices can prevent direct connections.

**If the remote says Reconnecting**, keep the icon and pairing. An older installation needs to reach a previously saved address once to download the update. If iOS has cleared the web app’s cache, the original installation address must be reachable to load its files again. Keep the Mac awake with AirControl running.

**Turn Off Away** closes AirControl’s private listener. Your system VPN stays as you left it. You can remove a built-in Mac node in [Tailscale Machines](https://login.tailscale.com/admin/machines).

## Nearby without a router

The optional [AirControl Nearby iPhone app](Docs/Nearby.md#aircontrol-nearby) uses Apple’s peer-to-peer Wi-Fi support. It’s available as an Xcode project. Approve it once on the Mac, then it looks for that Mac automatically. The Home Screen web app still uses Wi-Fi or Tailscale and keeps its existing pairing.

## Screen View

1. On the remote, tap **Screen View** beside **Keyboard**. New devices with mouse access have the switch on by default.
2. If macOS needs permission, choose **Saved Devices → Allow Screen Recording** on the Mac. Reopen AirControl if asked, then retry. For older devices or if you previously stopped sharing, check the device’s **Screen View** switch.
3. Swipe the preview to move the pointer, tap to click, or tap with two fingers to right-click. The view follows the display under your pointer.

Hold the phone upright to see the preview above the controls. Pinch to zoom, drag with two fingers to pan, and tap **1×** to reset. Turn the phone sideways for a larger picture with a sidebar and two-finger scrolling.

In **Screen View → ⋯ → Scale to Fit**, AirControl fits the whole display and uses a better-sized Mac display mode when one is available. Choose **Restore Mac Display Size** or close Screen View to return to the previous mode.

- **×** closes Screen View and stops the microphone.
- **Mic** starts Wispr Flow in the focused Mac text field. Use the secure [Voice setup](#voice-with-wispr-flow). Speak when the button turns red, then tap it again to stop.
- **Waveform** starts or stops the [Skydive mic](#skydive-mic). You can also start it before entering Screen View.
- **Keyboard** opens a text box while the Mac picture stays visible. Type or paste, then tap Send.
- **Return** and **Delete** send individual keys to the active Mac app. Use Return after sending text if the app needs it.

Switching apps, locking the Mac or disconnecting also ends the stream. Use **×** on the phone to leave Screen View and return to the remote. **Revoke Screen View** on the Mac removes screen access for that device. Revoking it or turning off mouse control also ends that device’s Apple Screen Sharing connection, which can lock the Mac again.

Joining never starts capture. Capture starts when the device opens Screen View. Only one device can view at once. AirControl keeps frames in memory and sends no display audio. Use this only on trusted networks. The secure Voice icon also supports Screen View. Protected video may appear black.

## Skydive mic

Use your iPhone as the microphone for [Skydive in ChatGPT for Mac](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac). You can talk continuously while watching the Mac in Screen View. Skydive must be available on your account. Complete its setup on your Mac first.

1. Open **AirControl → Voice** on the Mac. Enable Voice if needed. Choose **Install Skydive Mic** and approve the bundled installer once. If AirControl shows **Microphone installed. Restart your Mac to load it**, restart the Mac once.
2. In **Saved Devices**, enable **Skydive mic** for your iPhone. Check the device tag if several phones have the same name. Nearby enrollment alone never grants this permission.
3. Open **Skydive** in ChatGPT on the Mac and switch to Voice. In the secure AirControl web app, tap **Skydive mic**. Allow microphone access. Speak when the button turns red.

The phone stays awake where supported. Keep AirControl in the foreground. Tap the red Stop button to return to your usual Mac input. A manual input change takes priority. AirControl stops forwarding if the phone goes into the background, the Mac locks, the receiver disappears or the connection breaks.

**Stopping the phone mic leaves Skydive running.** It may hear your Mac’s usual microphone again. Mute Skydive on the Mac to end listening. Background listening counts toward ChatGPT usage, and Skydive can act while you speak. Keep the Mac screen in view.

The virtual input temporarily becomes the Mac’s default. Close other apps using the microphone first. The phone sends audio to the Mac over AirControl’s secure connection. ChatGPT handles what it receives according to your settings. AirControl saves no audio or transcript. This mode is experimental.

## Voice with Wispr Flow

Voice is an **experimental** option for macOS 15 or newer. It uses the [Wispr Flow desktop app](https://wisprflow.ai/) already on your Mac. AirControl supplies the virtual mic. There is no separate audio driver, Wispr API key or AirControl cloud service. The regular remote also works without Voice.

<p align="center"><img src="Docs/Voice.png" width="245" alt="Voice typing with the red Stop button during a simulated dictation"> &nbsp; <img src="Docs/Shortcuts.png" width="245" alt="Keyboard with Special keys expanded"></p>

**Already using Tailscale?** Choose **Set Up Voice → Enable Voice over Tailscale** if Voice is off. Use the mic in the existing private app. The private link already provides HTTPS, so you can skip the Wi-Fi certificate and installation steps.

**Wi-Fi only**

1. On the Mac, open Wispr Flow with [Push to talk](https://docs.wisprflow.ai/articles/6409258247-starting-your-first-dictation) set to **Fn**. In AirControl choose **Set Up Voice → Enable Voice**. Existing local Voice users can choose **Voice → Switch to Automatic HTTPS**.
2. Scan the QR once the Mac shows **Voice ready**. In Safari tap **Share → Add to Home Screen** with **Open as Web App** on.
3. Open the new icon and allow the mic when you first speak. No iPhone profile, domain purchase, or separate helper installation is needed with automatic HTTPS.

**Already using an old icon?** Existing connections stay available. From an HTTP icon, tap **… → Update version**, then **… → Voice typing → Open secure app**. Alternatively, scan the Mac’s Voice QR. Add the new address once because iOS ties each [Home Screen app](https://developer.apple.com/videos/play/wwdc2023/10120/) to the address it was installed from.

**How it stays local.** Safari requires HTTPS for [microphone capture](https://developer.mozilla.org/en-US/docs/Web/API/MediaDevices/getUserMedia). AirControl bundles the [Lancert helper](https://github.com/lucor/lancert-cli). With your consent it registers a random hostname for this Mac’s private address and obtains a [Let’s Encrypt certificate](https://letsencrypt.org/docs/challenge-types/#dns-01-challenge). The Mac checks for renewal while AirControl runs. At home, your phone sends commands and audio directly to the Mac over Wi-Fi. Wispr Flow handles transcription separately.

**Changing Wi-Fi.** Setup, renewal and public DNS lookups require internet. [Lancert publishes and retains the hostname and private IP](https://lancert.dev/privacy). By default, registration follows address changes on the same recognized network. To follow new private networks too, enable **Voice → Follow Wi-Fi changes automatically** on the Mac. AirControl reuses saved certificates when possible. This setting doesn’t change device permissions. On shared Wi-Fi, turn off **Auto-connect nearby devices** so strangers cannot join automatically. Saved devices still reconnect.

**Offline networks.** Some DNS resolvers block private addresses. **Use a Local Certificate** opens the optional profile setup. Match the full fingerprint on the Mac before enabling [iPhone trust](https://support.apple.com/en-ie/102390). Stop if Safari warns about the connection.

Click a Mac text field. Tap the trackpad mic and allow access. Speak after **Listening…**, then tap Stop. **More → Voice typing** opens the editor silently. AirControl switches Flow’s microphone during dictation and restores the previous input when possible. Your Mac’s default input stays unchanged.

**If you hear two falling notes**, dictation stopped unexpectedly or reached its two-minute limit. Check the text on your Mac, then tap the amber mic to try again. Stop and Close stay quiet. Supported phones also vibrate when Haptic feedback is on. If the phone suspends audio, AirControl asks the Mac to play its system alert when possible. Keep sound on to hear these alerts.

**Edit in the voice sheet.** Select All and Return act in the current field. Return can send a message in a chat app. Clear All needs a second tap within four seconds in the same field. Paste Last Dictation sends [Flow’s default Control–Command–V shortcut](https://docs.wisprflow.ai/articles/7971211038-Fix-text-not-pasting-after-dictation). Let Flow finish first. This shortcut can cancel processing if used too early.

**If you declined the microphone**, tap the large mic again. AirControl makes a fresh request on each attempt. If iOS remembers the denial, open the secure address in Safari, choose Page Menu → Website Settings → Microphone and choose Ask or Allow. [Apple’s site permission guide](https://support.apple.com/en-euro/guide/iphone/iphb01fc3c85/ios) covers these controls.

**If the automatic switch fails**, open Flow on the Mac and try again. The fallback uses [Show other devices in Flow](https://docs.wisprflow.ai/articles/8884408990). Select **AirControl Mic (Virtual)**, confirm on the phone and tap the mic again. Switch back manually if you used this fallback. Flow may use a physical mic when a virtual input disconnects.

**If no words appear**, check the selected microphone, Fn shortcut, Flow’s permissions and the Mac text field. Listening means an app opened the virtual input. AirControl cannot verify which app is listening or whether Flow inserted anything. Voice stops on disconnect, a detected focus change or after about two minutes.

**To turn Voice off**, choose **Disable Voice** on the Mac. This stops serving Voice and checking for renewals. Local credentials stay on this Mac for reuse. Existing public DNS and certificate records remain. If you installed a legacy iPhone profile, remove that profile in **Settings → General → VPN & Device Management** when you no longer use the local certificate.

## Manage your devices

Tap the Mac name at the top of the remote to open **Nearby Macs**. Each Mac has its own AirControl name, for example **Living Room Mac · Air Control 59189D**. The suffix stays the same across restarts and helps distinguish Macs with identical names. The Mac’s system name and local hostname stay unchanged.

<p align="center"><img src="Docs/Nearby.png" width="270" alt="Nearby Macs showing two example AirControl names"></p>

AirControl shows this Mac and others advertising AirControl on the same network. Choosing another Mac opens its local remote. A different address may open in Safari. The current Mac must be reachable to supply this list. If it’s offline, open the other Mac’s address directly or scan its QR.

The Mac remembers up to 12 approved devices. Use **Saved Devices** to rename one, toggle mouse and keyboard access or remove it. A linked Safari and Home Screen pair shares one permission and one removal. To add another phone, select **Add Device**. With automatic connections off, check the phone’s address before choosing **Allow** on the Mac. A QR scan still connects directly.

Opening the same icon after sleep, a Wi-Fi drop or a Mac restart reconnects using the saved keys. The ten-second online indicator only shows recent activity. If you clear website data, reinstall, switch addresses or lose the stored key, tap the Mac again. The regular HTTP remote and secure Voice remote use separate storage. Use the same Bonjour hostname to survive local IP changes. A browser with storage disabled can only remember this visit.

Close the Mac window to keep AirControl in the menu bar. Right-click the icon to pause all access or quit.

## Already allowed on the Mac?

After an ad hoc update, macOS can show the old copy as enabled while refusing the current copy. Quit other copies. Open Help in AirControl and choose **Show This Copy in Finder**. Under **System Settings → Privacy & Security → Accessibility**, remove only the old AirControl entry, then add and enable the trusted copy you just located. On macOS 27.0 through 27.2, look under **Device Control and Data Access**. Your saved pairings remain on the Mac.

## Getting the most from the remote

<p align="center"><img src="Docs/Playback.png" width="226" alt="An active playback timeline with elapsed and remaining time"> &nbsp; <img src="Docs/Keyboard.png" width="226" alt="A draft and the separate special keys"> &nbsp; <img src="Docs/HomeScreen.png" width="226" alt="Home Screen walkthrough in Safari"></p>

- **YouTube in Chrome** keeps the timeline visible when the video controls fade. AirControl estimates progress at normal speed until Chrome updates its timer. If you opened the remote midway through a video or changed playback speed, move the pointer over the video to refresh the time. Select the video before seeking. Jumps use [YouTube’s shortcuts](https://support.google.com/youtube/answer/7631406?hl=en) and may land a few seconds from the target. The remote supports English spoken times and clock timestamps. Live streams, ads and some other players have no usable timeline.
- **Other players** need a writable timeline that advances in the foreground. Allow a few seconds for detection. Play and pause still use your Mac’s media key.
- **Typing** follows the focused Mac field. Send inserts up to 4 KB of UTF-8. If the editor ignores input or changes its length, AirControl keeps the draft. Check the Mac before trying again. After a brief disconnect, reopen Keyboard on the same Mac to recover the draft. Closing the sheet yourself or reloading discards it. Password fields and dialogs are excluded. Some editors only accept one line. In a web editor, start with text before a tab or line break.
- **Home Screen** checks for updates whenever you open or return to AirControl. After an update on the Mac, your phone loads the new version automatically during a quiet moment. Open **… → Update version** to check manually. The icon, saved connection and preferences stay in place. The installation guide stays hidden in the installed app. A separate Safari data store may be unable to see that installation. The guide appears in iPhone or iPad Safari after seven successful actions and an idle pause. Choose **Do not show me again** to silence it for this site, or open it manually from **… → Add to Home Screen**. [Apple’s Safari walkthrough](https://support.apple.com/guide/iphone/iphea86e5236/ios) covers toolbar variations.

## Connections and privacy

The Mac hosts the remote. On a trusted LAN, controls need no account. Automatic Voice uses internet DNS and certificate services. Optional Away uses Tailscale’s account, coordination and encrypted [direct or relayed connections](https://tailscale.com/docs/reference/connection-types). Only Screen View sends images of the Mac display. During voice typing, audio goes from iPhone to Mac over the selected secure connection. AirControl keeps no recording or transcript. Any app using the virtual input can hear it. Wispr Flow handles transcription under its own account, network and privacy settings.

**Use a trusted network.** Commands and responses are authenticated and encrypted, and the regular remote loads its interface over local HTTP. Someone able to alter that page could take control of a pairing. Keep the QR code private. Pause AirControl on shared networks. See [how the connection works](Docs/Architecture.md).

## Build from source

Use macOS with Xcode 26 or newer selected, Node.js 22+ with npm and Go with automatic toolchain selection enabled (the helper module specifies Go 1.27). The build pins the two helpers under **Tools/Lancert** and **Tools/Away**. The DMG includes everything needed to run AirControl without Node, Go or Homebrew.

```sh
git clone https://github.com/akzarma/AirControl.git
cd AirControl
./build.sh
open build/AirControl.app
```

For local development, choose a consistent signing identity with `git config --local aircontrol.developmentIdentity "<Apple Development identity>"` before the first build. The build checks the previous certificate-signed app’s designated requirement and refuses an incompatible replacement. Keep the same bundle ID and install path for updates.

Run `./package.sh` to build a universal disk image with an Applications shortcut and SHA-256 checksum. Packaging uses a separate staging folder and ignores the checkout's local development identity. Release maintainers can supply `SIGN_IDENTITY` for Developer ID and `NOTARY_PROFILE` for notarization. For the local browser tests, install Python 3 and run the following in a virtual environment.

```sh
python3 -m pip install playwright
python3 -m playwright install webkit chromium
bash Tests/run.sh
bash Tests/phonemic.sh
```

Tests cover the native timeline and text checks, plus a loopback simulator for pairing, saved settings, gestures, explicit Send, playback, the walkthrough, lock confirmation and reconnection. The remote tests use simulated actions. Screen View tests use synthetic images to check both orientations, the sidebar, editing, gestures, access changes and cleanup. The interruption suite runs the screen and dictation together with a simulated microphone. To check the audio path on macOS 15+, run the following with AirControl and Flow idle.

```sh
bash Tests/voice.sh --interruptions
SKYDIVE_LONG=1 bash Tests/voice.sh --interruptions
bash Tests/voice.sh --connections
VOICE_WEBKIT=1 bash Tests/voice.sh
bash Tests/voice.sh
```

Run the Tailscale unit tests with `(cd Tools/Away && CGO_ENABLED=0 go test ./...)`. The optional `bash Tests/away.sh` integration check requires an active personal Tailscale login, HTTPS and an unused tailnet port 8430. It uses a real Tailscale connection with a synthetic desktop and a memory microphone. It checks private startup without a LAN, switching between direct Wi-Fi and Tailscale, live Screen View through a LAN rebind, a cached launch while offline and automatic reconnection. Turn off Away in AirControl before that check.

The connection check covers automatic and reviewed connections, three host restarts, Voice setup errors, the secure Home Screen handoff, explicit removal and an interrupted approval. The interruption check simulates a silent stream, loss of input, connection errors and backgrounding without creating a virtual device. The two audio tests create a disposable virtual input, use a generated tone in WebKit and Chromium, and measure 20 arrivals in a second Mac process. They use a simulated Fn adapter and leave the physical microphone, system trust and your Flow account alone. A successful result covers the audio path on one Mac. Use **Test Wispr Flow** for actual dictation and a paired iPhone to measure your Wi-Fi experience.

## Contribute

[Star AirControl](https://github.com/akzarma/AirControl) to follow the project or [open an issue](https://github.com/akzarma/AirControl/issues/new) with your macOS, browser and player versions. Pull requests are welcome. For a player compatibility report, describe what the timeline does during play, pause and seeking. Keep pairing codes, QR images and private addresses out of reports.

## License

[MIT](LICENSE). The web bundle includes the licenses for [noble-curves](https://github.com/paulmillr/noble-curves), [noble-hashes](https://github.com/paulmillr/noble-hashes) and [noble-ciphers](https://github.com/paulmillr/noble-ciphers).
