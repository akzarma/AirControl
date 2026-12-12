<p align="center"><img src="Web/icon-180.png" width="80" alt=""></p>
<h1 align="center">AirControl</h1>
<p align="center">An iPhone trackpad and movie remote for the Mac across the room.</p>
<p align="center"><strong><a href="https://github.com/akzarma/AirControl/releases/latest/download/AirControl.dmg">Download for Mac</a></strong> · <a href="https://github.com/akzarma/AirControl/releases/latest">Release notes and checksum</a></p>
<p align="center">macOS 14+ · Apple silicon and Intel · iPhone with Safari · Same local network</p>

<p align="center">
  <img src="Docs/Portrait.png" width="275" alt="The trackpad, media buttons and volume slider on iPhone">
  &nbsp;
  <img src="Docs/Devices.png" width="470" alt="The Mac menu bar window showing a saved iPhone and its mouse permission">
</p>

## Start watching

1. **On your Mac**, open [AirControl.dmg](https://github.com/akzarma/AirControl/releases/latest/download/AirControl.dmg), drag AirControl to Applications and open it. Look for the remote icon in the menu bar.
2. **Allow controls** using Enable in the Mac window. macOS asks for Accessibility so AirControl can move the pointer and send media shortcuts. Allow Local Network access if asked.
3. **On your iPhone**, join the same trusted home network and scan the QR code with Camera. If the local hostname doesn't open, use the numeric address in Safari and enter the six digits. The code expires after two minutes.
4. **For one-tap access**, choose Share → Add to Home Screen in Safari. Turn on Open as Web App when offered. If the new app needs a separate pairing, choose Pair iPhone on the Mac and enter its fresh code.

> **First launch** · The v0.2.0 preview is ad hoc signed and has no Apple notarization. macOS may block it. Check the download source and checksum. If you trust the app, follow [Apple’s first-open instructions](https://support.apple.com/en-us/102445) under System Settings → Privacy & Security → Open Anyway. You can also [build from source](#build-from-source).

## From the couch

| Action | Gesture or control |
| --- | --- |
| Move the pointer | Slide one finger. Adjust tracking speed with the sliders button. |
| Click, double-click or right-click | Tap once, twice or with two fingers. |
| Scroll | Slide two fingers vertically or horizontally. |
| Play or pause | Use the large center control. If a website ignores it, click the video and choose **… → Send Space bar**. |
| Change tracks or volume | Use the previous and next controls, drag the volume slider or tap the left speaker to mute. Fixed HDMI outputs need the TV remote. |
| Navigate a player | Select **Arrows** to reveal the directional pad and Return. Hold an arrow to repeat. Back sends Escape. |
| Full screen | Toggle the active supported app’s window with Control-Command-F. |
| Stay awake | Keep the display on for 30 minutes, 1 hour, 2 hours or 3 hours. |
| Lock | Tap the separate lock button and confirm. Unlock in person on the Mac. |

<p align="center"><img src="Docs/Landscape.png" width="820" alt="Landscape layout with a side rail, trackpad and playback controls"></p>

## Manage your devices

The Mac remembers up to 12 paired browsers or Home Screen apps. Open **Saved Devices** to rename one, toggle its mouse access or remove it. Pairings from older builds keep their media access and require you to turn on **Mouse control** once. A new pairing grants both kinds of access.

Your phone remembers the Mac and tracking speed for each web address. Tap the Mac name to see or forget it. Safari, a Home Screen app, a numeric IP and a local hostname can each have separate website storage. Use the QR hostname for a stable shortcut, or save a separate Home Screen icon for each Mac.

Close the Mac window to keep AirControl in the menu bar. Right-click the icon to pause all access or quit. If you update an ad hoc build, macOS may ask you to enable Accessibility again.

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

Run `./package.sh` to build a universal disk image with an Applications shortcut and SHA-256 checksum. For the local browser tests, install Python 3 and run the following in a virtual environment.

```sh
python3 -m pip install playwright
python3 -m playwright install webkit chromium
bash Tests/run.sh
```

Tests use a loopback-only simulator. They exercise pairing, device settings, gestures, playback, lock confirmation and reconnection without controlling the Mac.

## License

[MIT](LICENSE). The web bundle includes the licenses for [noble-curves](https://github.com/paulmillr/noble-curves), [noble-hashes](https://github.com/paulmillr/noble-hashes) and [noble-ciphers](https://github.com/paulmillr/noble-ciphers).
