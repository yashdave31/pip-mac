// Pip (agent): the only process that is always running. Menu bar icon + global hotkey + launcher.
// Deliberately AppKit/Carbon only (no SwiftUI, Combine, AVFoundation, CryptoKit) so idle memory stays minimal.
// All real work happens in PipCore, which this agent starts on demand.
import AppKit
import Carbon.HIToolbox
import ServiceManagement
import CoreAudio

let coreBundleID = "ai.skima.recorder"
let cmdName = Notification.Name("ai.skima.replay.cmd")
let stateName = Notification.Name("ai.skima.replay.state")

func clock(_ t: TimeInterval) -> String {
    let s = max(0, Int(t))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
}

final class Agent: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let toggleItem = NSMenuItem(title: "Start recording", action: #selector(toggle), keyEquivalent: "")
    let statusLine = NSMenuItem(title: "Ready", action: nil, keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Launch at login", action: #selector(toggleLogin), keyEquivalent: "")
    var phase = "idle", startedAt = 0.0, status = "Ready", uploading = false
    var ticker: Timer?
    var watchedDevice = AudioObjectID(kAudioObjectUnknown)
    var offered = false          // already offered during this mic session
    var prompt: NSPanel?
    var promptTimer: Timer?
    var promptIsEnd = false
    // end-of-call watch (only while recording)
    var endTimer: Timer?
    var callApp = "a call", callSeen = false, endAsked = false
    var missingSince: Date?
    var controlMenu = NSMenu()
    var animTimer: Timer?, blinkTimer: Timer?
    var appearanceObs: NSKeyValueObservation?
    var visibleObs: NSKeyValueObservation?
    var bobIndex = 0
    struct Frames { let open: NSImage, blink: NSImage, bob: [NSImage] }
    var frameCache: [Bool: Frames] = [:]          // keyed by "menu bar is dark"
    /// The menu bar's own appearance (light or dark, including macOS's wallpaper-based switching).
    var isDark: Bool { item.button?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    var frames: Frames {
        let d = isDark
        if let f = frameCache[d] { return f }
        let f = Frames(open: Agent.bird(dark: d), blink: Agent.bird(dark: d, blink: true),
                       bob: (0..<8).map { i in           // 8 frames at 8 fps, 1s per sway: a gentle head-bop
                           let t = Double(i) / 8 * 2 * .pi
                           return Agent.bird(dark: d, angle: 9 * sin(t), dy: 0.9 * (1 - cos(2 * t)) / 2, badge: true)
                       })
        frameCache[d] = f
        return f
    }
    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    var coreURL: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PipCore.app") }
    var coreRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: coreBundleID).isEmpty }

    func applicationDidFinishLaunching(_ n: Notification) {
        appearanceObs = item.button?.observe(\.effectiveAppearance, options: []) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
        }
        item.autosaveName = "pip.status"   // lets macOS remember (and us set) where the icon sits in the menu bar
        let m = NSMenu()
        let open = NSMenuItem(title: "Open Pip", action: #selector(show), keyEquivalent: "")
        for i in [open, toggleItem] { m.addItem(i) }
        statusLine.isEnabled = false
        m.addItem(statusLine)
        m.addItem(.separator())
        m.addItem(loginItem)
        m.addItem(NSMenuItem(title: "Quit Pip", action: #selector(quit), keyEquivalent: "q"))
        m.items.forEach { $0.target = self }
        m.delegate = self
        controlMenu = m                       // used by the Dock icon's menu and by right-clicking the menu bar icon
        item.button?.target = self            // left-click on the menu bar icon opens the app
        item.button?.action = #selector(statusClicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])

        // a tiny main menu so the Dock icon behaves like a normal app (and Cmd-Q works)
        let mainMenu = NSMenu(), appItem = NSMenuItem(), appMenu = NSMenu()
        mainMenu.addItem(appItem); appItem.submenu = appMenu
        let o = NSMenuItem(title: "Open Pip", action: #selector(show), keyEquivalent: "o"); o.target = self
        let qm = NSMenuItem(title: "Quit Pip", action: #selector(quit), keyEquivalent: "q"); qm.target = self
        appMenu.addItem(o); appMenu.addItem(qm)
        NSApp.mainMenu = mainMenu

        DistributedNotificationCenter.default().addObserver(forName: stateName, object: nil, queue: .main) { [weak self] n in
            guard let self, let u = n.userInfo else { return }
            self.phase = u["phase"] as? String ?? "idle"
            self.startedAt = u["startedAt"] as? Double ?? 0
            self.status = u["status"] as? String ?? ""
            self.uploading = u["uploading"] as? Bool ?? false
            self.refresh()
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == coreBundleID {
                self?.phase = "idle"; self?.uploading = false; self?.status = "Ready"; self?.refresh()
            }
        }
        if coreRunning { post("state") }   // agent restarted while core is alive: resync

        // upload leftovers: every 15 min, wake the core only if there are recordings waiting
        Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in self?.drainIfPending() }
        drainIfPending()
        refresh()
        registerHotKey()
        // Settings saved in the app: pick up a new shortcut right away.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("ai.skima.replay.config"), object: nil, queue: .main) { [weak self] _ in
            registerHotKey(); self?.refresh()
        }
        // The bird always stays on the menu bar: it can't be dragged off, and if anything hides it, it comes back.
        item.behavior = []; item.isVisible = true
        visibleObs = item.observe(\.isVisible, options: [.new]) { it, _ in if !it.isVisible { DispatchQueue.main.async { it.isVisible = true } } }
        // So it's there after a restart too: start at login once. The "Launch at login" switch in the menu turns it off for good.
        if !UserDefaults.standard.bool(forKey: "loginItemOffered") {
            UserDefaults.standard.set(true, forKey: "loginItemOffered")
            try? SMAppService.mainApp.register()
            loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        }
        startCallDetection()
        if CommandLine.arguments.contains("--debug-end-prompt") {   // dev aid: show the "call ended" question immediately
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.showEndPrompt(app: "Zoom") }
        }
        if CommandLine.arguments.contains("--debug-prompt") {   // dev aid: show the "on a call" offer immediately
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.showPrompt(app: "Zoom") }
        }
    }

    func refresh() {
        let rec = phase == "recording"
        guard let b = item.button else { return }
        b.contentTintColor = nil
        applyIcon(recording: rec)
        b.imagePosition = .imageLeft
        b.window?.sharingType = .none   // keep the menu bar icon out of screen shares
        NSApp.dockTile.badgeLabel = rec ? "REC" : nil   // the Dock icon shows REC while recording
        tick()
        toggleItem.title = (rec ? "Stop recording" : "Start recording") + "  (\(Hotkey.load().label))"
        statusLine.title = status
        updateEndWatch()
        ticker?.invalidate(); ticker = nil
        if rec { ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.tick() } }
    }

    // MARK: the menu bar bird: normal colours and an occasional blink when idle; a head-bop while listening.
    // Frames are drawn once (not on every refresh) and the timers only run while something is moving.

    func applyIcon(recording rec: Bool) {
        guard let b = item.button else { return }
        animTimer?.invalidate(); animTimer = nil
        blinkTimer?.invalidate(); blinkTimer = nil
        if rec {
            bobIndex = 0
            b.image = frames.bob[0]
            guard !reduceMotion else { return }
            let t = Timer(timeInterval: 0.125, repeats: true) { [weak self] _ in
                guard let self, let b = self.item.button else { return }
                let f = self.frames
                self.bobIndex = (self.bobIndex + 1) % f.bob.count
                b.image = f.bob[self.bobIndex]
            }
            RunLoop.main.add(t, forMode: .common)   // keeps moving while the menu is open
            animTimer = t
        } else {
            b.image = frames.open
            scheduleBlink()
        }
    }

    func scheduleBlink() {
        guard !reduceMotion else { return }
        let t = Timer(timeInterval: Double.random(in: 2.5...5.5), repeats: false) { [weak self] _ in
            guard let self, self.phase != "recording", let b = self.item.button else { return }
            b.image = self.frames.blink
            let back = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
                guard let self, self.phase != "recording" else { return }
                self.item.button?.image = self.frames.open
                self.scheduleBlink()
            }
            RunLoop.main.add(back, forMode: .common)
            self.blinkTimer = back
        }
        RunLoop.main.add(t, forMode: .common)
        blinkTimer = t
    }

    /// Pip in colour at menu-bar size. `angle` (degrees) and `dy` move the whole bird for the head-bop.
    static func bird(dark: Bool = false, angle: CGFloat = 0, dy: CGFloat = 0, blink: Bool = false, badge: Bool = false) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18))
        img.lockFocus()
        let g = NSGraphicsContext.current!
        g.saveGraphicsState()
        let xf = NSAffineTransform()
        xf.translateX(by: 9, yBy: 9.3 + dy); xf.rotate(byDegrees: angle); xf.scale(by: 0.86); xf.translateX(by: -9, yBy: -9)
        xf.concat()

        func oval(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, rotate: CGFloat = 0) -> NSBezierPath {
            let p = NSBezierPath(ovalIn: NSRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2))
            var t = AffineTransform(translationByX: cx, byY: cy)
            if rotate != 0 { t.rotate(byDegrees: rotate) }
            p.transform(using: t)
            return p
        }
        func hex(_ v: UInt32) -> NSColor { NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1) }

        // colours chosen to stand out against a light or a dark menu bar
        let body: UInt32 = dark ? 0x6CCB97 : 0x3E9F6C, belly: UInt32 = dark ? 0xEAF8EE : 0xE3F3E7
        let wing: UInt32 = dark ? 0x3FA06A : 0x25774A, tuft: UInt32 = dark ? 0x4DB57E : 0x1F6B43
        let beakC: UInt32 = dark ? 0xF6B552 : 0xF2A63B

        // thin cream outline (like a sticker) so the bird separates from any menu bar colour, blue wallpapers included
        let outlineColor = NSColor(srgbRed: 1, green: 0.99, blue: 0.96, alpha: 1)
        outlineColor.setStroke()
        let ring: [NSBezierPath] = [oval(9, 15.2, 1.1, 2.2), oval(6.9, 14.8, 1.0, 1.9, rotate: 28), oval(11.1, 14.8, 1.0, 1.9, rotate: -28),
                                    oval(3.6, 8, 1.7, 3, rotate: -14), oval(14.4, 8, 1.7, 3, rotate: 14), oval(9, 8.6, 6.4, 5.8)]
        for r in ring { r.lineWidth = 1.7; r.lineJoinStyle = .round; r.stroke() }
        let footRing = NSBezierPath()
        for x: CGFloat in [7.4, 10.6] { footRing.move(to: NSPoint(x: x, y: 3.6)); footRing.line(to: NSPoint(x: x, y: 1.5)) }
        footRing.lineWidth = 2.8; footRing.lineCapStyle = .round; footRing.stroke()

        // feet
        let feet = NSBezierPath()
        for x: CGFloat in [7.4, 10.6] { feet.move(to: NSPoint(x: x, y: 3.6)); feet.line(to: NSPoint(x: x, y: 1.5)) }
        feet.lineWidth = 1.2; feet.lineCapStyle = .round; hex(beakC).setStroke(); feet.stroke()
        // tuft, wings, body, belly
        hex(tuft).setFill()
        oval(9, 15.2, 1.1, 2.2).fill(); oval(6.9, 14.8, 1.0, 1.9, rotate: 28).fill(); oval(11.1, 14.8, 1.0, 1.9, rotate: -28).fill()
        hex(wing).setFill()
        oval(3.6, 8, 1.7, 3, rotate: -14).fill(); oval(14.4, 8, 1.7, 3, rotate: 14).fill()
        hex(body).setFill(); oval(9, 8.6, 6.4, 5.8).fill()
        hex(belly).setFill(); oval(9, 6.4, 3.9, 3.1).fill()
        // cheeks
        hex(0xF7A1A8).setFill(); oval(5.4, 7.4, 1.1, 0.8).fill(); oval(12.6, 7.4, 1.1, 0.8).fill()
        // eyes: open with a sparkle, or a thin line when blinking
        for cx: CGFloat in [6.9, 11.1] {
            if blink {
                hex(0x16201A).setFill(); oval(cx, 9.4, 1.3, 0.3).fill()
            } else {
                hex(0x16201A).setFill(); oval(cx, 9.5, 1.3, 1.3).fill()
                NSColor.white.setFill(); oval(cx + 0.45, 9.95, 0.45, 0.45).fill()
            }
        }
        // beak
        hex(beakC).setFill()
        let beak = NSBezierPath()
        beak.move(to: NSPoint(x: 8.2, y: 8.4)); beak.line(to: NSPoint(x: 9.8, y: 8.4)); beak.line(to: NSPoint(x: 9, y: 7.2)); beak.close()
        beak.fill()

        g.restoreGraphicsState()
        if badge {
            outlineColor.setFill(); NSBezierPath(ovalIn: NSRect(x: 12.0, y: 12.2, width: 5.4, height: 5.4)).fill()
            NSColor(srgbRed: 0.90, green: 0.28, blue: 0.24, alpha: 1).setFill(); NSBezierPath(ovalIn: NSRect(x: 12.7, y: 12.9, width: 4.0, height: 4.0)).fill()
        }
        img.unlockFocus()
        img.isTemplate = false
        return img
    }

    func tick() {
        guard let b = item.button else { return }
        // plain title: macOS draws it in the menu bar's own text colour, so it suits any wallpaper tint
        if phase == "recording" {
            b.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            b.title = " " + clock(Date().timeIntervalSince1970 - startedAt)
        } else {
            b.title = uploading ? " ↑" : ""
        }
    }

    // ServiceManagement is only touched when the menu is opened
    func menuNeedsUpdate(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    // MARK: talking to the core

    func post(_ cmd: String) {
        DistributedNotificationCenter.default().postNotificationName(cmdName, object: cmd, userInfo: nil, deliverImmediately: true)
    }

    func send(_ cmd: String) {
        if coreRunning { post(cmd); return }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.arguments = ["--cmd", cmd]
        cfg.activates = (cmd == "show")
        NSWorkspace.shared.openApplication(at: coreURL, configuration: cfg) { _, err in
            if let err { NSLog("Pip: could not start core: \(err)") }
        }
    }

    func drainIfPending() {
        guard !coreRunning else { return }
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
        let dir = FileManager.default.fileExists(atPath: movies.appendingPathComponent("Pip Recordings").path) ? movies.appendingPathComponent("Pip Recordings") : movies.appendingPathComponent("SkimaRecordings")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        // With auto-upload off, saved calls just wait for "Upload now"; only wake the app if something still needs transcribing.
        let auto = (try? Data(contentsOf: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SkimaRecorder/config.json")))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }.flatMap { $0["autoUpload"] as? Bool } ?? true
        let tracks = ((try? FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(".work").path)) ?? []).contains { $0.hasSuffix(".m4a") }
        if files.contains(where: { $0.hasSuffix(".mp4") }) && (auto || tracks) { send("drain") }
    }

    @objc func show() { send("show") }

    /// Left-click opens Pip; right-click (or control-click) shows the menu.
    @objc func statusClicked() {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true {
            item.menu = controlMenu; item.button?.performClick(nil); item.menu = nil
        } else { show() }
    }

    // Clicking the Dock icon (or launching Pip again) opens the window
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { show(); return true }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { controlMenu }
    @objc func toggle() { send("toggle") }
    @objc func quit() {
        if coreRunning { post("quit") }
        NSApp.terminate(nil)
    }
    @objc func toggleLogin() {
        do { if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } }
        catch {
            let a = NSAlert(); a.messageText = "Launch at login"; a.informativeText = "\(error.localizedDescription)\n(Works from the installed app in /Applications.)"; a.runModal()
        }
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }
}

// MARK: call detection. Event-driven (no polling): wakes only when the microphone starts or stops being used.

let meetingApps: [(prefix: String, name: String)] = [
    ("us.zoom.xos", "Zoom"), ("com.microsoft.teams", "Teams"), ("com.tinyspeck.slackmacgap", "Slack"),
    ("com.google.Chrome", "Chrome"), ("com.apple.Safari", "Safari"), ("com.apple.WebKit", "Safari"),
    ("company.thebrowser.Browser", "Arc"), ("com.microsoft.edgemac", "Edge"), ("com.brave.Browser", "Brave"),
    ("org.mozilla.firefox", "Firefox"), ("com.cisco.webexmeetingsapp", "Webex"), ("com.apple.FaceTime", "FaceTime"),
    ("com.hnc.Discord", "Discord"), ("com.skype.skype", "Skype"), ("net.whatsapp.WhatsApp", "WhatsApp"),
]

extension Agent {
    func startCallDetection() {
        listenToDefaultInput()
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, .main) { [weak self] _, _ in
            self?.listenToDefaultInput()   // headphones plugged in, etc.
        }
    }

    private func defaultInput() -> AudioObjectID {
        var dev = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &dev)
        return dev
    }

    private func micRunning(_ dev: AudioObjectID) -> Bool {
        var v: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(dev, &addr, 0, nil, &size, &v) == noErr && v != 0
    }

    func listenToDefaultInput() {
        let dev = defaultInput()
        guard dev != AudioObjectID(kAudioObjectUnknown), dev != watchedDevice else { return }
        watchedDevice = dev
        var addr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(dev, &addr, .main) { [weak self] _, _ in self?.micStateChanged() }
        micStateChanged()
    }

    func micStateChanged() {
        let on = micRunning(watchedDevice)
        NSLog("Pip agent: mic in use = \(on)")
        guard on else { offered = false; hidePrompt(); return }   // call ended: arm again
        guard !offered, phase == "idle" else { return }
        // wait a moment so a short beep or dictation doesn't trigger it, then see who is using the mic
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.offered, self.phase == "idle", self.micRunning(self.watchedDevice) else { return }
            guard self.offerEnabled() else { return }
            let app = self.meetingUsingMic()
            NSLog("Pip agent: meeting app using mic = \(app ?? "none")")
            if let app { self.offered = true; self.showPrompt(app: app) }
        }
    }

    /// While recording: has the call app let go of the mic? Ask once to stop. (Per-process info needs macOS 14.2+, so older Macs never see this.)
    func updateEndWatch() {
        let recording = phase == "recording"
        if !recording {
            endTimer?.invalidate(); endTimer = nil
            callSeen = false; endAsked = false; missingSince = nil
            if promptIsEnd { hidePrompt() }
            return
        }
        guard endTimer == nil else { return }
        if #available(macOS 14.2, *) {} else { return }
        callSeen = meetingUsingMic() != nil   // recording started during a call
        endTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.endWatchTick() }
    }

    private func endWatchTick() {
        guard phase == "recording", offerEnabled() else { return }
        if let app = meetingUsingMic() {
            callApp = app; callSeen = true; missingSince = nil
            if endAsked || promptIsEnd { endAsked = false; if promptIsEnd { hidePrompt() } }   // they are back on the call
            return
        }
        guard callSeen, !endAsked else { return }
        let since = missingSince ?? Date(); missingSince = since
        // 8 s of silence from the call app: long enough that muting or a reconnect doesn't trigger it
        if Date().timeIntervalSince(since) >= 8 {
            endAsked = true
            NSLog("Pip agent: call ended, asking to stop")
            showEndPrompt(app: callApp)
        }
    }

    /// Reads the shared settings file (written by the app) so the "Offer to record" switch takes effect immediately.
    func offerEnabled() -> Bool {
        let f = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SkimaRecorder/config.json")
        guard let d = try? Data(contentsOf: f), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return true }
        return (j["offerCalls"] as? Bool) ?? true
    }

    /// Name of a known meeting app currently capturing the mic, if any. (Per-process info needs macOS 14.2+.)
    private func meetingUsingMic() -> String? {
        if let f = ProcessInfo.processInfo.environment["PIP_FAKE_CALL"], FileManager.default.fileExists(atPath: f) { return "Zoom" }   // dev aid for testing
        guard #available(macOS 14.2, *) else { return "a call" }
        var size: UInt32 = 0
        var list = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &list, 0, nil, &size) == noErr, size > 0 else { return nil }
        var procs = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &list, 0, nil, &size, &procs) == noErr else { return nil }
        for p in procs {
            var running: UInt32 = 0, rsize = UInt32(MemoryLayout<UInt32>.size)
            var ra = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyIsRunningInput,
                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(p, &ra, 0, nil, &rsize, &running) == noErr, running != 0 else { continue }
            var bid: Unmanaged<CFString>?, bsize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var ba = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyBundleID,
                                                mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(p, &ba, 0, nil, &bsize, &bid) == noErr, let id = bid?.takeRetainedValue() as String? else { continue }
            if id.hasPrefix("ai.skima.") { continue }   // that's us
            if let m = meetingApps.first(where: { id.hasPrefix($0.prefix) }) { return m.name }
        }
        return nil
    }

    // MARK: the offer: a small panel under the menu bar, kept out of screen shares

    func showPrompt(app: String) {
        let titles = app == "a call" ? ["Something just grabbed your mic", "Something is using your mic", "Sounds like a call is starting"]
                                     : ["\(app) just grabbed your mic", "\(app) is using your mic", "Sounds like a call on \(app)"]
        showPanel(titles: titles, subs: ["Want Pip to listen in?", "Should Pip take notes?", "Want this one on record?", "Shall Pip listen in?"],
                  primary: "Record it", primaryWidth: 88, action: #selector(promptRecord))
    }

    /// The call ended while Pip is still recording: ask, never stop on its own.
    func showEndPrompt(app: String) {
        let who = app == "a call" ? "The call" : app
        showPanel(titles: ["Looks like the call ended", "\(who) let go of your mic", "Call over?"],
                  subs: ["Stop recording?", "Want Pip to stop here?", "Ready to stop and write it down?"],
                  primary: "Stop recording", primaryWidth: 118, action: #selector(promptStop), secondary: "Keep going", secondaryWidth: 92, isEnd: true)
    }

    func showPanel(titles: [String], subs: [String], primary: String, primaryWidth: CGFloat, action: Selector,
                   secondary: String = "Not now", secondaryWidth: CGFloat = 70, isEnd: Bool = false) {
        hidePrompt()
        promptIsEnd = isEnd
        let w: CGFloat = 360, h: CGFloat = 84
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating; panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.sharingType = .none; panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let box = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h)); box.wantsLayer = true
        box.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0.992, blue: 0.972, alpha: 1).cgColor
        box.layer?.cornerRadius = 16; box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor(srgbRed: 0.902, green: 0.867, blue: 0.788, alpha: 1).cgColor

        let ink = NSColor(srgbRed: 0.118, green: 0.165, blue: 0.133, alpha: 1)
        let title = NSTextField(labelWithString: titles.randomElement()!)
        title.font = .systemFont(ofSize: 13, weight: .semibold); title.textColor = ink
        title.frame = NSRect(x: 18, y: 50, width: w - 36, height: 18)
        let sub = NSTextField(labelWithString: subs.randomElement()!)
        sub.font = .systemFont(ofSize: 12); sub.textColor = NSColor(srgbRed: 0.361, green: 0.392, blue: 0.345, alpha: 1)
        sub.frame = NSRect(x: 18, y: 32, width: 170, height: 16)

        // Fixed colours, own drawing: system bezels turn unreadable on a non-activating panel and in dark mode.
        func pill(_ t: String, _ action: Selector, fg: NSColor, bg: NSColor, border: NSColor?, x: CGFloat, w bw: CGFloat) -> NSButton {
            let b = NSButton(frame: NSRect(x: x, y: 14, width: bw, height: 28))
            b.isBordered = false; b.target = self; b.action = action
            b.attributedTitle = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: fg])
            b.wantsLayer = true; b.layer?.cornerRadius = 14; b.layer?.backgroundColor = bg.cgColor
            if let border { b.layer?.borderWidth = 1; b.layer?.borderColor = border.cgColor }
            return b
        }
        let rec = pill(primary, action, fg: .white, bg: NSColor(srgbRed: 0.169, green: 0.478, blue: 0.310, alpha: 1), border: nil, x: w - 16 - 8 - secondaryWidth - primaryWidth, w: primaryWidth)
        rec.keyEquivalent = "\r"
        let later = pill(secondary, #selector(hidePromptAction), fg: ink, bg: .white,
                         border: NSColor(srgbRed: 0.871, green: 0.863, blue: 0.804, alpha: 1), x: w - 16 - secondaryWidth, w: secondaryWidth)
        [title, sub, rec, later].forEach { box.addSubview($0) }
        panel.contentView = box
        if let i = CommandLine.arguments.firstIndex(of: "--dump-offer"), let r = box.bitmapImageRepForCachingDisplay(in: box.bounds) {   // dev aid
            for (n, ap) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                box.appearance = NSAppearance(named: ap); box.cacheDisplay(in: box.bounds, to: r)
                try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1] + "_\(n).png"))
            }
        }

        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(x: f.maxX - w - 16, y: f.maxY - h - 12))
        }
        panel.orderFrontRegardless()
        prompt = panel
        promptTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in self?.hidePrompt() }
    }

    @objc func promptRecord() { hidePrompt(); toggle() }
    @objc func promptStop() { hidePrompt(); if phase == "recording" { toggle() } }
    @objc func hidePromptAction() { hidePrompt() }
    func hidePrompt() {
        promptTimer?.invalidate(); promptTimer = nil; promptIsEnd = false
        prompt?.orderOut(nil); prompt = nil   // free the panel
    }
}

// ⌃⌥R toggles recording from anywhere (Carbon hotkeys need no extra permission).
// First launch: ask macOS to put the icon at the right edge (next to the clock), so a crowded menu bar hides
// OTHER apps' icons behind the notch instead of ours. If the user drags it elsewhere, we leave that alone.
let positionKey = "NSStatusItem Preferred Position pip.status"
if UserDefaults.standard.object(forKey: positionKey) == nil { UserDefaults.standard.set(0.0, forKey: positionKey) }

if let i = CommandLine.arguments.firstIndex(of: "--dump-icon"), i + 1 < CommandLine.arguments.count {   // dev aid: contact sheets on light, dark and blue bars
    let backgrounds: [(String, Bool, NSColor, NSColor)] = [
        ("light", false, NSColor(srgbRed: 0.90, green: 0.90, blue: 0.88, alpha: 1), .black),
        ("dark", true, NSColor(srgbRed: 0.16, green: 0.16, blue: 0.17, alpha: 1), .white),
        ("blue", true, NSColor(srgbRed: 0.24, green: 0.49, blue: 0.85, alpha: 1), .white)]
    for (name, dark, bg, text) in backgrounds {
        let still = [Agent.bird(dark: dark), Agent.bird(dark: dark, blink: true)]
        let bops = (0..<4).map { k -> NSImage in let t = Double(k) / 4 * 2 * .pi
            return Agent.bird(dark: dark, angle: 9 * sin(t), dy: 0.9 * (1 - cos(2 * t)) / 2, badge: true) }
        let scale: CGFloat = 8, cols = 7
        let size = NSSize(width: CGFloat(cols) * 18 * scale, height: 18 * scale)
        let out = NSImage(size: size); out.lockFocus()
        bg.setFill(); NSRect(origin: .zero, size: size).fill()
        for (k, f) in (still + bops).enumerated() { f.draw(in: NSRect(x: CGFloat(k) * 18 * scale, y: 0, width: 18 * scale, height: 18 * scale)) }
        NSAttributedString(string: "12:34", attributes: [.foregroundColor: text, .font: NSFont.monospacedDigitSystemFont(ofSize: 44, weight: .medium)])
            .draw(at: NSPoint(x: 6.15 * 18 * scale, y: 48))
        out.unlockFocus()
        if let t = out.tiffRepresentation, let r = NSBitmapImageRep(data: t), let d = r.representation(using: .png, properties: [:]) {
            try? d.write(to: URL(fileURLWithPath: "\(CommandLine.arguments[i + 1])/bird_\(name).png"))
        }
    }
    exit(0)
}

var agent: Agent!

/// The user's record shortcut, from the shared settings file (default ⌃⌥R).
enum Hotkey {
    static func load() -> (key: UInt32, mods: UInt32, label: String) {
        let f = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("SkimaRecorder/config.json")
        let j = (try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        return (UInt32((j["hotkeyKey"] as? Int) ?? 15), UInt32((j["hotkeyMods"] as? Int) ?? (controlKey | optionKey)), (j["hotkeyLabel"] as? String) ?? "⌃⌥R")
    }
}

var hotKeyRef: EventHotKeyRef?
var hotKeyHandlerInstalled = false
/// (Re)registers the shortcut. Carbon hotkeys need no extra permission. If the chosen combo is taken by something else, fall back to ⌃⌥R.
func registerHotKey() {
    if !hotKeyHandlerInstalled {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { agent.toggle() }
            return noErr
        }, 1, &spec, nil, nil)
        hotKeyHandlerInstalled = true
    }
    if let r = hotKeyRef { UnregisterEventHotKey(r); hotKeyRef = nil }
    let hk = Hotkey.load()
    let id = EventHotKeyID(signature: OSType(0x534B4D41), id: 1)
    if RegisterEventHotKey(hk.key, hk.mods, id, GetApplicationEventTarget(), 0, &hotKeyRef) != noErr {
        NSLog("Pip: shortcut \(hk.label) is taken, using ⌃⌥R")
        RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}

let app = NSApplication.shared
agent = Agent()
app.delegate = agent
app.setActivationPolicy(.regular)   // a normal app: Dock icon always visible
// An idle, window-less app can be quietly ended by macOS ("automatic termination"). Pip must stay up to show its icon.
ProcessInfo.processInfo.disableAutomaticTermination("Pip lives in the menu bar")
ProcessInfo.processInfo.disableSuddenTermination()
app.run()
