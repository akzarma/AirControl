<p align="center"><img src="Web/icon-180.png" width="80" alt=""></p>
<h1 align="center">AirControl</h1>
<p align="center">An iPhone trackpad and movie remote for the Mac across the room.</p>
<p align="center"><strong><a href="https://github.com/akzarma/AirControl/releases/latest/download/AirControl.dmg">Download for Mac</a></strong> · <a href="https://github.com/akzarma/AirControl/releases/latest">Release notes and checksum</a></p>
<p align="center">macOS 14+ · Apple silicon and Intel · iPhone with Safari · Same local network</p>

<p align="center">
  <img src="Docs/Portrait.png" width="275" alt="The trackpad, media buttons and level buttons on iPhone">
  &nbsp;
  <img src="Docs/Devices.png" width="470" alt="The Mac menu bar window showing a saved iPhone and its mouse and keyboard permission">
</p>

## Start watching

1. **On your Mac**, open [AirControl.dmg](https://github.com/akzarma/AirControl/releases/latest/download/AirControl.dmg), drag AirControl to Applications and open it. Look for the remote icon in the menu bar.
2. **Allow controls** using Enable in the Mac window. macOS asks for Accessibility so AirControl can move the pointer, insert text and send media shortcuts. Allow Local Network access if asked.
3. **On your iPhone**, join the same trusted home network and scan the QR code with Camera. If the local hostname doesn't open, use the numeric address in Safari and enter the six digits. The code expires after two minutes.
4. **For one-tap access**, choose Share → Add to Home Screen in Safari. Turn on Open as Web App when offered. If the new app needs a separate pairing, choose Pair iPhone on the Mac and enter its fresh code.

> **First launch** · The v0.3.0 preview is ad hoc signed and has no Apple notarization. macOS may block it. Check the download source and checksum. If you trust the app, follow [Apple’s first-open instructions](https://support.apple.com/en-us/102445) under System Settings → Privacy & Security → Open Anyway. You can also [build from source](#build-from-source).

## From the couch

| Action | Gesture or control |
| --- | --- |
| Move the pointer | Slide one finger. Adjust tracking speed with the sliders button. |
| Click, double-click or right-click | Tap once, twice or with two fingers. |
| Scroll | Slide two fingers vertically or horizontally. |
| Play or pause | Use the large center control. If a website ignores it, click the video and choose **… → Send Space bar**. |
| Change tracks or seek | Use Previous and Next. When the foreground player exposes a writable, advancing timeline, drag the playhead and release to jump. The timeline disappears on pause. |
| Adjust volume | Tap **Volume** to reveal the slider. Tap the left speaker to mute or unmute. Fixed HDMI outputs need the TV remote. |
| Adjust brightness | Tap **Brightness**. The MacBook display takes priority when connected to a TV. Other monitors may need their own controls. |
| Type or paste | Click a regular text field on the Mac. Open the keyboard next to Trackpad settings, type or paste, check the destination and tap the up arrow to send. Special keys act immediately. |
| Adjust feedback | Open **Trackpad settings → Haptic feedback**. Direct taps can tick on supported phones. iOS controls the strength. |
| Navigate a player | Select **Arrows** to reveal the directional pad and Return. Hold an arrow to repeat. Back sends Escape. |
| Full screen | Toggle the active supported app’s window with Control-Command-F. |
| Stay awake | Keep the display on for 30 minutes, 1 hour, 2 hours or 3 hours. |
| Lock | Tap the separate lock button and confirm. Unlock in person on the Mac. |

<p align="center"><img src="Docs/Landscape.png" width="820" alt="Landscape layout with a side rail, trackpad and playback controls"></p>

## Manage your devices

The Mac remembers up to 12 paired browsers or Home Screen apps. Open **Saved Devices** to rename one, toggle its mouse and keyboard access or remove it. Pairings from older builds keep their media access and require you to turn on **Mouse and keyboard** once. New pairs have mouse and keyboard access. Devices with mouse access in 0.2 also get keyboard access with this update.

Your phone remembers the Mac, tracking speed and haptic preference for each web address. Tap the Mac name to see or forget it. Safari, a Home Screen app, a numeric IP and a local hostname can each have separate website storage. Use the QR hostname for a stable shortcut, or save a separate Home Screen icon for each Mac.

Close the Mac window to keep AirControl in the menu bar. Right-click the icon to pause all access or quit.

## Already allowed on the Mac?

After an ad hoc update, macOS can show the old copy as enabled while refusing the current copy. Quit other copies. Open Help in AirControl and choose **Show This Copy in Finder**. Under **System Settings → Privacy & Security → Accessibility**, remove only the old AirControl entry, then add and enable the trusted copy you just located. On macOS 27.0 through 27.2, look under **Device Control and Data Access**. Your saved pairings remain on the Mac.

## Getting the most from the remote

<p align="center"><img src="Docs/Playback.png" width="226" alt="An active playback timeline with elapsed and remaining time"> &nbsp; <img src="Docs/Keyboard.png" width="226" alt="A draft and the separate special keys"> &nbsp; <img src="Docs/HomeScreen.png" width="226" alt="Home Screen walkthrough in Safari"></p>

- **Playback** depends on the foreground app. Live streams, hidden controls and some browser players have no usable timeline. Keep the player in front. AirControl checks for movement for a few seconds before showing a seek bar. Play and pause still use your Mac’s media key.
- **Typing** requires a supported foreground browser, player or editor. The draft stays on the phone until Send. Close the sheet to discard it. The limit is 4 KB of UTF-8 per send. Password fields and dialogs are excluded. Some fields accept only one line.
- **Home Screen** help appears in iPhone or iPad Safari after seven successful actions and an idle pause. Choose **Do not show me again** to silence it for this site, or open it manually from **… → Add to Home Screen**. [Apple’s Safari walkthrough](https://support.apple.com/guide/iphone/iphea86e5236/ios) covers toolbar variations.

## Local network and privacy

The phone talks directly to the Mac over your private Wi-Fi or wired LAN. No account, analytics, cloud service or VPN is required. The Mac hosts every asset. AirControl sends control events and status, with no screen or audio stream.

**Use a trusted network.** Commands and responses are authenticated and encrypted, but Safari loads the web interface over local HTTP. Someone able to alter that page could take control of a pairing. Keep the QR code private. Pause AirControl on shared networks. See [how the connection works](Docs/Architecture.md).

## Build from source

Use macOS with Xcode 26 or newer selected and Node.js 22 or newer with npm. The release app bundles the web remote and runs without Node.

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
```

Tests cover the native timeline and text checks, plus a loopback simulator for pairing, saved settings, gestures, explicit Send, playback, the walkthrough, lock confirmation and reconnection. They never control your Mac.

## Contribute

[Star AirControl](https://github.com/akzarma/AirControl) to follow the project or [open an issue](https://github.com/akzarma/AirControl/issues/new) with your macOS, browser and player versions. Pull requests are welcome. For a player compatibility report, describe what the timeline does during play, pause and seeking. Keep pairing codes, QR images and private addresses out of reports.

## License

[MIT](LICENSE). The web bundle includes the licenses for [noble-curves](https://github.com/paulmillr/noble-curves), [noble-hashes](https://github.com/paulmillr/noble-hashes) and [noble-ciphers](https://github.com/paulmillr/noble-ciphers).
