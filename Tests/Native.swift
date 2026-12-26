import Foundation

// Pure value tests. No calls to a user's player, screen, keyboard or clipboard.
@main struct NativeChecks {
  static func main() {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let fresh = Peer(id: "test", name: "iPhone", added: Date(), pointer: true)
    precondition(fresh.canViewScreen && fresh.permitsSignIn("test"))
    precondition(!fresh.permitsSignIn("unpaired"))
    var installed = fresh
    installed.homeKey = "home"
    precondition(installed.permitsSignIn("home") && !installed.permitsSignIn("test"))
    installed.setSignIn(false)
    installed.homeKey = "replacement"
    let optedOut = try! JSONDecoder().decode(Peer.self, from: JSONEncoder().encode(installed))
    precondition(!optedOut.canUnlock)
    let old = Data(#"{"id":"test","name":"iPhone","added":0,"pointer":true,"screenView":true}"#.utf8)
    let existing = try! JSONDecoder().decode(Peer.self, from: old)
    precondition(!existing.canUnlock)
    var localOnly = fresh
    localOnly.setSignIn(true)
    precondition(localOnly.canUnlock)
    localOnly.homeKey = "different"
    precondition(!localOnly.canUnlock)
    localOnly.unlockKey = localOnly.homeKey
    precondition(localOnly.canUnlock)
    localOnly.screenView = false
    precondition(!localOnly.canUnlock)
    print("PASS · New paired devices can request sign-in. Existing choices, key changes and revocations are respected")
    func login() -> SignInConnection { SignInConnection(stream: UUID(), key: "fixture", now: 0) }
    var live = login()
    precondition(live.update(now: 1, locked: true) == .login)
    precondition(live.update(now: 3, locked: true, foreground: true) == .login)
    precondition(live.update(now: 7, locked: false) == .controls)
    precondition(live.update(now: 10, locked: false, foreground: true) == .controls)
    precondition(live.update(now: 16, locked: false) == .controls)
    precondition(live.update(now: 18, locked: false, foreground: true) == .ended)
    var local = login()
    precondition(local.update(now: 2, locked: false, foreground: true) == .ended)
    var expired = login()
    precondition(expired.update(now: 90, locked: true, foreground: true) == .ended)
    for next in [true, nil] as [Bool?] {
      var phone = login()
      precondition(phone.update(now: 2, locked: true, foreground: true) == .login)
      precondition(phone.update(now: 3, locked: false) == .controls)
      precondition(phone.update(now: 4, locked: next) == .ended)
      precondition(phone.update(now: 5, locked: true, foreground: true) == .ended)
    }
    print("PASS · Sign-in lifetime, foreground expiry, relock, local unlock and account switch")
    var disabled = fresh
    precondition(!disabled.canUseSkydive)
    disabled.skydiveMic = true
    precondition(disabled.canUseSkydive)
    disabled.pointer = false
    precondition(!disabled.canUseSkydive)
    precondition(!disabled.canViewScreen)
    disabled.pointer = true
    for value in [false, nil] as [Bool?] {
      disabled.screenView = value
      let decoded = try! JSONDecoder().decode(Peer.self, from: JSONEncoder().encode(disabled))
      precondition(!decoded.canViewScreen && decoded.screenView == value)
    }
    print("PASS · Screen View defaults on for new devices, old and revoked grants stay off")
    let firstMac = try! Pairing(folder: root)
    let secondMac = try! Pairing(folder: root.appendingPathComponent("Second"))
    precondition(firstMac.automaticNearby)
    try! firstMac.setAutomaticNearby(false)
    let manual = try! Pairing(folder: root)
    precondition(!manual.automaticNearby && manual.publicKey == firstMac.publicKey)
    try! manual.setAutomaticNearby(true)
    let automatic = try! Pairing(folder: root)
    precondition(automatic.automaticNearby && automatic.publicKey == firstMac.publicKey)
    print("PASS · Nearby connections default to automatic and the checkbox survives a restart")
    firstMac.computerName = "Living Room MacBook"
    secondMac.computerName = firstMac.computerName
    precondition(firstMac.serviceName.hasPrefix("Living Room MacBook · Air Control "))
    precondition(firstMac.serviceName != secondMac.serviceName)
    precondition(firstMac.serviceSuffix == (try! Pairing(folder: root)).serviceSuffix)
    firstMac.computerName = String(repeating: "Mac 👨‍👩‍👦", count: 10)
    precondition(
      firstMac.serviceName.utf8.count <= 63
        && firstMac.serviceName.hasSuffix(firstMac.serviceSuffix))
    print("PASS · Stable, distinct Bonjour labels preserve their suffix for long Unicode names")
    var selected = "Built-in mic"
    var choices = [
      "Auto-detect (Default)", "Built-in mic", "AirControl Mic (Virtual) (Aggregate)", "USB",
    ]
    var attempts = [String]()
    var routing = FlowInput {
      choices.map { name in
        FlowInput.Choice(
          name: name, checked: selected == name, enabled: true,
          choose: {
            attempts.append(name)
            selected = name
            return true
          })
      }
    }
    precondition(routing.begin() == .switching && routing.ready())
    precondition(routing.restore() && selected == "Built-in mic")
    selected = choices[0]
    precondition(routing.begin() == .switching && routing.ready())
    choices[0] = "Auto-detect (New device)"
    precondition(routing.restore() && selected == choices[0])
    precondition(routing.begin() == .switching && routing.ready())
    selected = "USB"
    precondition(routing.restore() && selected == "USB")
    selected = choices[2]
    let previousCount = attempts.count
    precondition(routing.begin() == .ready && routing.restore() && attempts.count == previousCount)
    choices.remove(at: 2)
    precondition(routing.begin() == .unavailable && attempts.count == previousCount)
    var delayedDevice = "Local"
    var nextChoice = ""
    var slow = FlowInput {
      ["Local", "AirControl Mic (Virtual)"].map { name in
        FlowInput.Choice(
          name: name, checked: name == delayedDevice, enabled: true,
          choose: {
            nextChoice = name
            return true
          })
      }
    }
    precondition(slow.begin() == .switching && !slow.ready())
    delayedDevice = nextChoice
    precondition(slow.ready() && !slow.restore() && nextChoice == "Local")
    delayedDevice = nextChoice
    precondition(slow.restore() && slow.prior == nil)
    print("PASS · Temporary Flow input, restore, manual override and missing device")
    let invalid = [
      "Volume", "Zoom", "Live seek", "Brightness", "Download progress", "Playback speed",
    ]
    for label in invalid {
      precondition(
        MediaPosition.read(label: label, description: "", value: 50, maximum: 300) == nil)
    }
    precondition(MediaPosition.read(label: "Seek", description: "", value: 0.4, maximum: 1) == nil)
    precondition(
      MediaPosition.read(label: "Seek", description: "", value: 20, maximum: .infinity) == nil)
    precondition(
      MediaPosition.read(label: "Seek", description: "", value: 100, maximum: 100) == nil)
    let unit = MediaPosition.read(
      label: "Scrubber", description: "1:05 / 2:10", value: 0.5, maximum: 1)!
    precondition(unit.seconds == 65 && unit.duration == 130)
    let full = MediaPosition.read(
      label: "Seek slider", description: "", value: 2174, maximum: 5437)!
    let advanced = MediaPosition.read(
      label: "Seek slider", description: "", value: 2175, maximum: 5437)!
    let first = PlayingTrack(full, at: 20, previous: nil)
    precondition(first.state(at: 20) == nil)
    let moving = PlayingTrack(advanced, at: 21, previous: first)
    precondition(moving.state(at: 21.5)?["position"] as? Double == 2175.5)
    precondition(moving.state(at: 24) == nil)
    let repeated = PlayingTrack(advanced, at: 22, previous: moving)
    precondition(repeated.state(at: 22)?["id"] as? String == moving.id)
    let resumed = PlayingTrack(
      MediaPosition(value: 2177, maximum: 5437, duration: 5437), at: 23, previous: repeated)
    precondition(resumed.id == moving.id && resumed.rate == 1)
    let stalled = PlayingTrack(advanced, at: 23, previous: repeated)
    precondition(stalled.state(at: 23.6) == nil)
    precondition(PlayingTrack(advanced, at: 24, previous: stalled).state(at: 24) == nil)
    precondition(PlayingTrack(full, at: 22, previous: moving).state(at: 22) == nil)
    let frozen = YouTubePlayer.position("0 Minutes 2 Seconds of 10 Minutes 34 Seconds")!
    precondition(frozen.seconds == 2 && frozen.duration == 634)
    precondition(
      YouTubePlayer.position("1 Minute 1 Second of 1 Hour 3 Minutes 1 Second")?.duration == 3781)
    precondition(YouTubePlayer.position("1:01 / 1:03:01")?.seconds == 61)
    for bad in [
      "Live", "2 of 10", "100%", "2:00 of 1:00", "1:65 / 3:00", "0:01 of 26:00:00",
      "2 minutes of LIVE",
    ] {
      precondition(YouTubePlayer.position(bad) == nil)
    }
    var buttons = MediaButtons()
    buttons.observe("Next", classes: [], native: false)
    buttons.observe("Pause", classes: [], native: false)
    precondition(!buttons.next && buttons.state(motion: .inferred, moving: false, resumable: false) == nil)
    buttons.observe("Next track", classes: ["ytp-button-disabled"], native: false)
    precondition(!buttons.next)
    buttons.observe("Next", classes: ["ytp-next-button"], native: false)
    buttons.observe("Pause (k)", classes: ["ytp-play-button"], native: false)
    precondition(buttons.state(motion: .inferred, moving: false, resumable: false)?["status"] as? String == "playing")
    let skips = buttons.state(motion: .playing, moving: true, resumable: false)
    precondition(skips?["next"] as? Bool == true && skips?["previous"] as? Bool == false)
    precondition(buttons.state(motion: .stopped, moving: true, resumable: true) == nil)
    precondition(buttons.state(motion: .paused, moving: false, resumable: false) == nil)
    precondition(buttons.state(motion: .paused, moving: false, resumable: true)?["status"] as? String == "paused")
    precondition(YouTubePlayer.motion(["paused-mode"]) == .paused)
    precondition(YouTubePlayer.motion(["paused-mode", "ended-mode"]) == .stopped)
    precondition(PlayingTrack(advanced, at: 22, previous: moving, motion: .paused).state(at: 22) == nil)
    print("PASS · Idle tabs, enabled skip controls, unseekable playback, resume and end")
    for mode in ["ended-mode", "unstarted-mode", "ad-showing", "ytp-live"] {
      precondition(YouTubePlayer.motion(["playing-mode", mode]) == .stopped)
    }
    let buffering = YouTubePlayer.motion(["playing-mode", "buffering-mode"])
    precondition(buffering == .buffering)
    precondition(
      PlayingTrack(frozen, at: 22, previous: nil, motion: buffering).state(at: 22) == nil)
    precondition(
      PlayingTrack(advanced, at: 22, previous: moving, motion: buffering).id == moving.id)
    precondition(
      PlayingTrack(advanced, at: 24, previous: moving, motion: buffering).state(at: 24) == nil)
    let hidden = YouTubePlayer.motion(["playing-mode", "ytp-autohide", "ytp-livebadge-color"])
    precondition(hidden == .hiddenControls && YouTubePlayer.motion([]) == .stopped)
    var yt = PlayingTrack(frozen, at: 20, previous: nil, motion: .playing)
    let videoID = yt.id
    for time in 21...65 where time != 42 {
      yt = PlayingTrack(frozen, at: Double(time), previous: yt, motion: hidden)
      precondition(yt.state(at: Double(time))?["id"] as? String == videoID)
      precondition(yt.state(at: Double(time))?["position"] as? Double == Double(time - 18))
    }
    precondition(yt.state(at: 68) == nil)
    precondition(PlayingTrack(frozen, at: 66, previous: yt, motion: .stopped).state(at: 66) == nil)
    let updated = YouTubePlayer.position("0 Minutes 50 Seconds of 10 Minutes 34 Seconds")!
    let visible = PlayingTrack(updated, at: 66, previous: yt, motion: .playing)
    precondition(visible.id == videoID && visible.state(at: 66)?["position"] as? Double == 50)
    precondition(PlayingTrack(frozen, at: 69, previous: yt, motion: hidden).id != videoID)
    precondition(PlayingTrack(full, at: 66, previous: yt, motion: .playing).id != videoID)
    print(
      "PASS · Chrome spoken time, auto-hidden controls, missed polls, pause, ad and stale video rejection"
    )
    precondition(PlayingTrack(unit, at: 22, previous: moving).state(at: 22) == nil)
    precondition(moving.destination(120, target: moving.id, latest: advanced, now: 21.2) == 120)
    precondition(moving.destination(120, target: "changed", latest: advanced, now: 21.2) == nil)
    precondition(moving.destination(120, target: moving.id, latest: unit, now: 21.2) == nil)
    precondition(moving.destination(6000, target: moving.id, latest: advanced, now: 21.2) == nil)
    precondition(moving.destination(-1, target: moving.id, latest: advanced, now: 21.2) == nil)
    precondition(moving.destination(500, target: moving.id, latest: advanced, now: 24) == nil)
    precondition(KeyboardInput.validText("Movie night 🎬\nनमस्ते"))
    precondition(KeyboardInput.validText(String(repeating: "🪴", count: 1024)))
    precondition(!KeyboardInput.validText(String(repeating: "🪴", count: 1025)))
    precondition(!KeyboardInput.validText("test\u{1b}"))
    precondition(!KeyboardInput.validText(""))
    let sample = String(repeating: "a", count: 19) + "🪴\nनमस्ते\t👩🏽‍💻" + String(repeating: "y", count: 21)
    let packets = KeyboardInput.packets(sample)!
    precondition(packets.allSatisfy {
      !$0.isEmpty && $0.count <= 20 && $0.first != 9 && $0.first != 10
    })
    precondition(packets.map { String(decoding: $0, as: UTF16.self) }.joined() == sample)
    precondition(KeyboardInput.packets("\nTest") == nil && KeyboardInput.packets("\tTest") == nil)
    precondition(KeyboardInput.packets("a" + String(repeating: "\n", count: 20)) == nil)
    func position(_ count: Int?, _ at: Int, _ length: Int = 0) -> KeyboardInput.Position {
      KeyboardInput.Position(count: count, selection: CFRange(location: at, length: length))
    }
    let empty = position(0, 0)
    precondition(!empty.confirms(empty, units: 5))
    precondition(!empty.confirms(position(3, 3), units: 5))
    precondition(empty.confirms(position(5, 5), units: 5))
    let selectedText = position(10, 3, 4)
    precondition(selectedText.confirms(position(10, 7), units: 4))
    precondition(!selectedText.confirms(selectedText, units: 4))
    precondition(selectedText.confirms(position(8, 5), units: 2))
    precondition(position(nil, 5).confirms(position(nil, 7), units: 2))
    precondition(!position(nil, 5).confirms(position(nil, 5), units: 2))
    precondition(KeyboardInput.keys.count == 18)
    precondition(
      KeyboardInput.keys["copy"]?.code == 8 && KeyboardInput.keys["copy"]?.flags == .maskCommand)
    precondition(
      KeyboardInput.keys["paste"]?.code == 9 && KeyboardInput.keys["paste"]?.needsField == true)
    precondition(KeyboardInput.keys["redo"]?.flags == [.maskCommand, .maskShift])
    precondition(KeyboardInput.keys["command"] == nil)
    for (swipe, key) in [("left", "right"), ("right", "left"), ("up", "up"), ("down", "down")] {
      let shortcut = KeyboardInput.workspaceSwipes[swipe]
      precondition(shortcut?.code == KeyboardInput.keys[key]?.code && shortcut?.flags == [.maskControl, .maskNumericPad])
    }
    print("PASS · Only moving timelines, fresh playback targets, seek bounds and Unicode drafts.")
  }
}
