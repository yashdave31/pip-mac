import AppKit
import SwiftUI
import Combine

// PipCore: the full app. Started on demand by the tiny menu bar agent (Pip) and quits after ~30s idle,
// so the heavy frameworks (SwiftUI, capture, encoding) are not resident while nothing is happening.

if CommandLine.arguments.contains("--selftest") { SigV4.selfTest(); exit(0) }
// Dev aid: `PipCore --replay-page transcript.json out.html <video-url>` writes the replay page for inspection.
if let i = CommandLine.arguments.firstIndex(of: "--replay-page"), i + 3 < CommandLine.arguments.count {
    let a = CommandLine.arguments
    let tf = (try? JSONDecoder().decode(TFile.self, from: Data(contentsOf: URL(fileURLWithPath: a[i + 1]))))
    let html = Transcript.html(title: "Call on Wed 18 Nov 2026, 2:03 PM", subtitle: "00:22 · recorded with Pip", transcript: tf, videoURL: a[i + 3])
    try? html.write(to: URL(fileURLWithPath: a[i + 2]), atomically: true, encoding: .utf8)
    exit(0)
}

let cmdName = Notification.Name("ai.skima.replay.cmd")      // agent -> core
let stateName = Notification.Name("ai.skima.replay.state")  // core -> agent

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let s = AppState.shared
    var window: NSWindow?
    var bag = Set<AnyCancellable>()
    var idleTicks = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)   // light, warm theme in all system modes
        buildMainMenu()

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--bench"), i + 1 < args.count, let secs = Double(args[i + 1]) { runBench(secs); return }
        if let i = args.firstIndex(of: "--e2e"), i + 1 < args.count, let secs = Double(args[i + 1]) { runE2E(secs); return }

        DistributedNotificationCenter.default().addObserver(forName: cmdName, object: nil, queue: .main) { [weak self] n in
            let c = n.object as? String ?? ""
            MainActor.assumeIsolated { self?.handle(c) }
        }
        s.$phase.combineLatest(s.$progress, s.$recordings)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.broadcast() }.store(in: &bag)

        Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in Task { @MainActor in self?.s.drain() } }
        Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in Task { @MainActor in self?.idleCheck() } }

        s.drain()
        handle(args.firstIndex(of: "--cmd").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } ?? "show")
        broadcast()
    }

    // MARK: commands from the agent

    func handle(_ cmd: String) {
        switch cmd {
        case "show": showWindow()
        case "toggle": Task { await s.toggle() }
        case "drain": s.drain()
        case "state": broadcast()
        case "quit": NSApp.terminate(nil)
        default: break
        }
    }

    func broadcast() {
        let phase: String
        switch s.phase { case .idle: phase = "idle"; case .starting: phase = "starting"; case .recording: phase = "recording"; case .saving: phase = "saving" }
        DistributedNotificationCenter.default().postNotificationName(
            stateName, object: nil,
            userInfo: ["phase": phase, "startedAt": s.startedAt?.timeIntervalSince1970 ?? 0,
                       "status": s.statusLine, "uploading": s.isUploading],
            deliverImmediately: true)
    }

    /// Quit ~30s after nothing is happening, so memory goes back to the system.
    func idleCheck() {
        let busy = s.phase != .idle || window?.isVisible == true || s.isUploading || s.transcribing != nil
        idleTicks = busy ? 0 : idleTicks + 1
        if idleTicks >= 3 { NSApp.terminate(nil) }
    }

    // MARK: window

    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.title = "Pip"
            w.titlebarAppearsTransparent = true      // header runs under the traffic lights
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.backgroundColor = NSColor(srgbRed: 0.973, green: 0.969, blue: 0.945, alpha: 1)
            w.minSize = NSSize(width: 860, height: 560)
            w.isReleasedWhenClosed = false
            w.sharingType = .none   // keep this window out of screen shares
            w.delegate = self
            window = w
        }
        if window?.contentViewController == nil {   // SwiftUI view tree only lives while the window is open
            window?.contentViewController = NSHostingController(rootView: MainView())
            window?.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        s.refreshPermissions()
    }

    func windowWillClose(_ n: Notification) {
        window?.contentViewController = nil
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }
    func applicationDidBecomeActive(_ n: Notification) { if window?.isVisible == true { s.refreshPermissions() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard s.phase == .recording else { return .terminateNow }
        Task { @MainActor in await s.stop(); NSApp.reply(toApplicationShouldTerminate: true) }   // finalize the file first
        return .terminateLater
    }

    // Dev aid: record N seconds, then run the real pipeline (transcribe + upload if configured) and log the outcome.
    func runE2E(_ secs: Double) {
        NSApp.setActivationPolicy(.accessory)
        s.config.askConsent = false
        Task { @MainActor in
            await s.start()
            guard s.phase == .recording else { logLine("e2e: could not start"); exit(2) }
            try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            await s.stop()      // stop() kicks off the pipeline
            for _ in 0..<180 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if let r = s.recordings.first, r.transcript != .pending { break }
            }
            if let r = s.recordings.first { logLine("e2e: transcript=\(r.transcript?.rawValue ?? "off") state=\(r.state.rawValue) tUploaded=\(r.tUploaded == true) tError=\(r.tError ?? "-") error=\(r.error ?? "-")") }
            // if it uploaded, also make the 7-day replay link (it lands on the clipboard) so it can be fetched and checked
            if let r = s.recordings.first, r.state == .uploaded, r.key != nil {
                s.copyReplayLink(r)
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                logLine("e2e: replay link requested (check clipboard)")
            }
            exit(0)
        }
    }

    // Dev aid: record N seconds with no UI, no consent prompt, no upload, then delete the file and exit.
    func runBench(_ secs: Double) {
        NSApp.setActivationPolicy(.accessory)
        s.benchMode = true; s.config.askConsent = false
        Task { @MainActor in
            await s.start()
            guard s.phase == .recording else { logLine("bench: could not start (permissions?)"); exit(2) }
            try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
            await s.stop()
            if !CommandLine.arguments.contains("--keep") {   // --keep leaves the file for inspection
                if let r = s.recordings.first { try? FileManager.default.removeItem(at: s.dir.appendingPathComponent(r.file)) }
                s.recordings.removeAll { $0.state == .pending }
            }
            exit(0)
        }
    }

    // Minimal main menu: ⌘Q, and Edit so ⌘V works when pasting keys into settings.
    func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem(); main.addItem(appItem)
        let app = NSMenu(); appItem.submenu = app
        app.addItem(withTitle: "Quit Pip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let editItem = NSMenuItem(); main.addItem(editItem)
        let edit = NSMenu(title: "Edit"); editItem.submenu = edit
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = main
    }
}

// Dev aid: `PipCore --snapshot <dir>` renders the screens to PNGs.
@MainActor func snapshots(to dir: String, dark: Bool = false) {
    func png<V: View>(_ v: V, _ w: CGFloat, _ h: CGFloat, _ name: String) {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h), styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: v)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = host; host.frame = NSRect(x: 0, y: 0, width: w, height: h)
        host.layoutSubtreeIfNeeded()
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }
    func words(_ who: String, _ start: Double, _ text: String) -> [TWord] {
        var t = start
        return text.split(separator: " ").map { w in defer { t += 0.32 }; return TWord(w: String(w), s: t, e: t + 0.28, who: who) }
    }
    let st = AppState.shared
    st.skipPermissionRefresh = true; st.setupSkipped = true
    st.screenOK = true; st.micOK = true; st.recordings = []
    png(MainView(), 960, 640, "empty")

    st.config.bucket = "halden-calls"; st.config.accessKey = "GOOG1E"; st.hasSecret = true
    let now = Date()
    st.recordings = [
        Recording(file: "2026-11-18_14-03-48.mp4", date: now, duration: 1334, bytes: 212_000_000, state: .uploaded, uri: "gs://halden-calls/recordings/a.mp4", transcript: .done, key: "recordings/2026-11-18/2026-11-18_14-03-48.mp4", speakers: 3, title: "Acme renewal call"),
        Recording(file: "2026-11-18_11-30-00.mp4", date: now.addingTimeInterval(-9000), duration: 2460, bytes: 301_000_000, state: .pending, transcript: .pending),
        Recording(file: "2026-11-17_16-45-00.mp4", date: now.addingTimeInterval(-86400), duration: 1080, bytes: 98_000_000, state: .uploaded, transcript: .done, key: "k", speakers: 2),
        Recording(file: "2026-11-17_10-00-00.mp4", date: now.addingTimeInterval(-92000), duration: 900, bytes: 60_000_000, state: .uploaded, transcript: .done, key: "k2", speakers: 2)]
    // Each website page gets its own people and call (PIP_SAMPLE=sales|support|business|general).
    typealias Seg = (String, Double, String)
    let kind = ProcessInfo.processInfo.environment["PIP_SAMPLE"] ?? "sales"
    var segs: [Seg]; var names: [String: String]; var callTitle: String; var nSpeakers: Int
    switch kind {
    case "support":
        callTitle = "Whitfield QBR"; names = ["Speaker 1": "Dana Whitfield"]; nSpeakers = 2
        segs = [("You", 0, "Thanks for joining, Dana. How has the new support setup worked out for your team?"),
                ("Speaker 1", 12, "Honestly, it is night and day. Response time dropped from two days to two hours."),
                ("You", 26, "That is great to hear. Anything still frustrating?"),
                ("Speaker 1", 34, "Not a thing. The team loves it. We want to add ten more seats, and we are renewing for two years."),
                ("You", 52, "Wonderful. I will send the quote today and set up training for the new team."),
                ("Speaker 1", 66, "Perfect. Thank you, this has been the best change we made this year."),
                ("You", 80, "Thank you, Dana. That really means a lot to the whole team.")]
    case "business":
        callTitle = "Fabrikam scope call"; names = ["Speaker 1": "Mei Tanaka", "Speaker 2": "Rafael Duarte"]; nSpeakers = 3
        segs = [("You", 0, "Thanks both. Let us confirm the scope for phase one, then the budget and the timeline."),
                ("Speaker 1", 12, "We need the reporting dashboard and the data import. The mobile app can wait until phase two."),
                ("Speaker 2", 30, "Our budget for phase one is around forty thousand, and it has to be approved by the end of the quarter."),
                ("You", 48, "That works. I would plan eight weeks, starting the first Monday of next month."),
                ("Speaker 1", 66, "Eight weeks is fine as long as we can review a demo every two weeks."),
                ("You", 80, "Agreed. I will send the written proposal by Friday with the milestones.")]
    case "general":
        callTitle = "Project kickoff"; names = ["Speaker 1": "Priya Nair", "Speaker 2": "Daniel Okafor"]; nSpeakers = 3
        segs = [("You", 0, "Welcome, everyone. Today we agree who owns what, and the launch date."),
                ("Speaker 1", 12, "Design will be ready by the fifteenth, then we hand off to engineering."),
                ("Speaker 2", 28, "Engineering needs two weeks of testing before we can launch."),
                ("You", 44, "So the launch is the thirtieth. Priya owns design and Daniel owns testing."),
                ("Speaker 1", 60, "Can we review progress every Tuesday?"),
                ("You", 68, "Yes, Tuesdays at ten. I will send the invite.")]
    default:
        callTitle = "Northwind discovery call"; names = ["Speaker 1": "Amara Osei", "Speaker 2": "Jonas Lindqvist"]; nSpeakers = 3
        segs = [("You", 0, "Thanks for making time, both of you. I would like to start with how your team handles renewals today, then show you the dashboard."),
                ("Speaker 1", 14, "Sure. We run about forty accounts a month, and most of the tracking still lives in spreadsheets and email threads."),
                ("Speaker 2", 31, "Follow-ups are our biggest gap. Deals go quiet and nobody notices for a week."),
                ("You", 44, "That is exactly where automated reminders help. Let me share my screen and walk through a sample workflow."),
                ("Speaker 1", 80, "Does this connect to Salesforce? That is where our reps spend their day."),
                ("You", 92, "Yes, the Salesforce sync is built in. I would suggest a two-week pilot on one team before we talk about rollout.")]
    }
    st.recordings[0].title = callTitle; st.recordings[0].speakers = nSpeakers
    let sample = TFile(engine: "parakeet", duration: 130, words: segs.flatMap { words($0.0, $0.1, $0.2) }, names: names)
    if let d = try? JSONEncoder().encode(sample) { try? d.write(to: st.transcriptURL(st.recordings[0])) }
    st.selectedID = st.recordings[0].id
    png(MainView(), 960, 640, "library")
    st.query = ["support": "renewing", "business": "budget", "general": "launch"][kind] ?? "pilot"
    png(MainView(), 960, 640, "search")
    st.query = ""
    st.phase = .recording; st.elapsed = 581; st.startedAt = now.addingTimeInterval(-581); st.currentTitle = "Globex demo"
    png(MainView(), 960, 640, "recording")
    st.phase = .idle; st.currentTitle = ""
    st.config.autoUpload = false; st.recordings[1].transcript = .done; st.selectedID = st.recordings[1].id
    png(MainView(), 960, 640, "manual")
    st.config.autoUpload = true; st.selectedID = st.recordings[0].id
    st.screenOK = false; st.setupSkipped = false
    png(MainView(), 960, 640, "setup")
    st.screenOK = true; st.setupSkipped = true
    png(SettingsView(close: {}), 560, 700, "settings")
    png(AdvancedSection(model: .constant("auto"), transcribe: true, video: .constant("sharp"), languages: .constant(["en", "hi"]), indic: .constant("whisper:openai_whisper-large-v3_947MB"), hindiScript: .constant("devanagari")).padding(30).frame(width: 560).background(Theme.linen), 560, 780, "advanced")
    png(SpeakersSheet(rec: st.recordings[0]), 520, 560, "speakers")
    try? FileManager.default.removeItem(at: st.transcriptURL(st.recordings[0]))
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    if let i = CommandLine.arguments.firstIndex(of: "--snapshot") { snapshots(to: CommandLine.arguments[i + 1]); exit(0) }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
