<p align="center"><img src="Web/icon-180.png" width="80" alt=""></p>
<h1 align="center">AirControl</h1>
<p align="center">An iPhone trackpad, keyboard and movie remote for the Mac across the room.</p>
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

> **First launch** · The v0.4.0 preview is ad hoc signed and has no Apple notarization. macOS may block it. Check the download source and checksum. If you trust the app, follow [Apple’s first-open instructions](https://support.apple.com/en-us/102445) under System Settings → Privacy & Security → Open Anyway. You can also [build from source](#build-from-source).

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
| Type or paste | Click a regular text field on the Mac. Open the keyboard next to Trackpad settings, type or paste, check the destination and tap the up arrow to send. Expand **Special keys** for Copy, Paste, Cut, Select All, Undo, Redo and navigation. These act immediately. |
| Dictate into a Mac field | Set up [Voice with Wispr Flow](#voice-with-wispr-flow), then tap the microphone next to the keyboard. |
| Adjust feedback | Open **Trackpad settings → Haptic feedback**. Direct taps can tick on supported phones. iOS controls the strength. |
| Navigate a player | Select **Arrows** to reveal the directional pad and Return. Hold an arrow to repeat. Back sends Escape. |
| Full screen | Toggle the active supported app’s window with Control-Command-F. |
| Stay awake | Keep the display on for 30 minutes, 1 hour, 2 hours or 3 hours. |
| Lock | Tap the separate lock button and confirm. Unlock in person on the Mac. |

<p align="center"><img src="Docs/Landscape.png" width="820" alt="Landscape layout with a side rail, trackpad and playback controls"></p>

## Voice with Wispr Flow

Voice is an **experimental** option for macOS 15 or newer. It uses the [Wispr Flow desktop app](https://wisprflow.ai/) already on your Mac. AirControl supplies the virtual mic. There is no separate audio driver, Wispr API key or AirControl cloud service. The regular remote also works without Voice.

<p align="center"><img src="Docs/Voice.png" width="245" alt="Voice typing with the red Stop button during a simulated dictation"> &nbsp; <img src="Docs/Shortcuts.png" width="245" alt="Keyboard with Special keys expanded"></p>

1. Open **AirControl → Voice → Enable Voice** on the Mac. This creates **AirControl Mic (Virtual)** and starts a second, secure address. The macOS default microphone stays unchanged.
2. Open Wispr Flow and set [Push to talk](https://docs.wisprflow.ai/articles/6409258247-starting-your-first-dictation) to **Fn**. Leave your usual input selected. AirControl uses Flow’s **Dictation → Microphone** menu to switch inputs when you start and switch back when you finish. This requires an accessible, English-language menu and may depend on your Flow version. A mic you select yourself while speaking takes priority.
3. To check the Mac before pairing, open **Test Wispr Flow** in AirControl, then click **Run Test**. The generated phrase “AirControl voice test” should appear in the blank field. This sends a real dictation through Flow, which may process and save it. Skip this check if you prefer.
4. Safari requires [a secure context for the mic](https://developer.mozilla.org/en-US/docs/Web/API/MediaDevices/getUserMedia). Scan AirControl’s **Public certificate** QR on your iPhone. In **Settings → Profile Downloaded → More Details**, compare the entire SHA-256 fingerprint with the Mac. **Install only if all bytes match.** Then enable that certificate under **Settings → General → About → Certificate Trust Settings**. [Apple’s certificate trust guide](https://support.apple.com/en-us/102390) explains this device-wide setting. Skip Voice if you prefer to keep trust settings unchanged.
5. Choose **Pair Secure Remote** on the Mac and scan the new QR with the iPhone. The secure address uses the Mac’s local hostname on port 8428. Stop if Safari reports a certificate warning. Pair this address separately and add it to the Home Screen. The old HTTP icon still works for other controls.
6. Click a regular text field on the Mac and leave it focused. Open the remote mic and tap the large mic. Allow Safari microphone access. Wait for **Listening…**, speak, then tap **Stop**. Leave the field selected while Flow finishes inserting text.

**Edit in the voice sheet.** Select All and Return act in the current field. Return can send a message in a chat app. Clear All needs a second tap within four seconds in the same field. Paste Last Dictation sends [Flow’s default Control–Command–V shortcut](https://docs.wisprflow.ai/articles/7971211038-Fix-text-not-pasting-after-dictation). Let Flow finish first. This shortcut can cancel processing if used too early.

**If you declined the microphone**, tap the large mic again. AirControl makes a fresh request on each attempt. If iOS remembers the denial, open the secure address in Safari, choose Page Menu → Website Settings → Microphone and choose Ask or Allow. [Apple’s site permission guide](https://support.apple.com/en-euro/guide/iphone/iphb01fc3c85/ios) covers these controls.

**If the automatic switch fails**, open Flow on the Mac and try again. The fallback uses [Show other devices in Flow](https://docs.wisprflow.ai/articles/8884408990). Select **AirControl Mic (Virtual)**, confirm on the phone and tap the mic again. Switch back manually if you used this fallback. Flow may use a physical mic when a virtual input disconnects.

**If no words appear**, check the selected microphone, Fn shortcut, Flow’s permissions and the Mac text field. Listening means an app opened the virtual input. AirControl cannot verify which app is listening or whether Flow inserted anything. Voice stops on disconnect, a detected focus change or after about two minutes.

**To remove Voice**, choose **Disable Voice** in the Mac setup window, then remove the matching AirControl profile on iPhone under **Settings → General → VPN & Device Management**. Disabling Voice keeps the local certificate available for reuse and does not change iPhone trust. If the Mac is renamed or the certificate expires, renew in Voice Setup and replace the old profile after checking the new fingerprint.

## Manage your devices

The Mac remembers up to 12 paired browsers or Home Screen apps. Open **Saved Devices** to rename one, toggle its mouse and keyboard access or remove it. Pairings from older builds keep their media access and require you to turn on **Mouse and keyboard** once. New pairs have mouse and keyboard access. Devices with mouse access in 0.2 also get keyboard access with this update.

Your phone remembers the Mac, tracking speed and haptic preference for each web address. Tap the Mac name to see or forget it. Safari, a Home Screen app, a numeric IP and a local hostname can each have separate website storage. Use the QR hostname for a stable shortcut, or save a separate Home Screen icon for each Mac.

Close the Mac window to keep AirControl in the menu bar. Right-click the icon to pause all access or quit.

## Already allowed on the Mac?

After an ad hoc update, macOS can show the old copy as enabled while refusing the current copy. Quit other copies. Open Help in AirControl and choose **Show This Copy in Finder**. Under **System Settings → Privacy & Security → Accessibility**, remove only the old AirControl entry, then add and enable the trusted copy you just located. On macOS 27.0 through 27.2, look under **Device Control and Data Access**. Your saved pairings remain on the Mac.

## Getting the most from the remote

<p align="center"><img src="Docs/Playback.png" width="226" alt="An active playback timeline with elapsed and remaining time"> &nbsp; <img src="Docs/Keyboard.png" width="226" alt="A draft and the separate special keys"> &nbsp; <img src="Docs/HomeScreen.png" width="226" alt="Home Screen walkthrough in Safari"></p>

- **Playback** depends on the foreground app. Live streams, hidden controls and some browser players have no usable timeline. Keep the player in front. AirControl checks for movement for a few seconds before showing a seek bar. Play and pause still use your Mac’s media key.
- **Typing** follows the active Mac window and focused element while the sheet is open. Most fields that expose macOS Accessibility information work. The draft stays on the phone until Send. Close the sheet to discard it. The limit is 4 KB of UTF-8 per send. Password fields and dialogs are excluded. Some fields accept only one line.
- **Home Screen** launches use a monochrome logo, and versioned assets are cached in the background. Reload to pick up a Mac update. If iOS retains an old launch screen, add the updated address to the Home Screen again. The installation guide stays hidden in the installed app. A separate Safari data store may be unable to see that installation. The guide appears in iPhone or iPad Safari after seven successful actions and an idle pause. Choose **Do not show me again** to silence it for this site, or open it manually from **… → Add to Home Screen**. [Apple’s Safari walkthrough](https://support.apple.com/guide/iphone/iphea86e5236/ios) covers toolbar variations.

## Local network and privacy

The phone talks directly to the Mac over your private Wi-Fi or wired LAN. The Mac hosts every remote asset. AirControl has no accounts, analytics, VPN requirement or video stream. During voice typing, audio goes from iPhone to Mac over the secure local connection. AirControl keeps no recording or transcript. Any app using the virtual input can hear it. Wispr Flow handles transcription under its own account, network and privacy settings.

**Use a trusted network.** Commands and responses are authenticated and encrypted, and the regular remote loads its interface over local HTTP. Someone able to alter that page could take control of a pairing. Keep the QR code private. Pause AirControl on shared networks. See [how the connection works](Docs/Architecture.md).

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

Tests cover the native timeline and text checks, plus a loopback simulator for pairing, saved settings, gestures, explicit Send, playback, the walkthrough, lock confirmation and reconnection. The remote tests use simulated actions. To check the audio path on macOS 15+, run the following with AirControl and Flow idle.

```sh
VOICE_WEBKIT=1 bash Tests/voice.sh
bash Tests/voice.sh
```

These tests create a disposable virtual input, use a generated tone in WebKit and Chromium, and measure 20 arrivals in a second Mac process. They use a simulated Fn adapter and leave the physical microphone, system trust and your Flow account alone. A successful result covers the audio path on one Mac. Use **Test Wispr Flow** for actual dictation and a paired iPhone to measure your Wi-Fi experience.

## Contribute

[Star AirControl](https://github.com/akzarma/AirControl) to follow the project or [open an issue](https://github.com/akzarma/AirControl/issues/new) with your macOS, browser and player versions. Pull requests are welcome. For a player compatibility report, describe what the timeline does during play, pause and seeking. Keep pairing codes, QR images and private addresses out of reports.

## License

[MIT](LICENSE). The web bundle includes the licenses for [noble-curves](https://github.com/paulmillr/noble-curves), [noble-hashes](https://github.com/paulmillr/noble-hashes) and [noble-ciphers](https://github.com/paulmillr/noble-ciphers).
