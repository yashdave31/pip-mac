import AppKit
import AVFoundation
import CoreGraphics

struct Recording: Codable, Identifiable, Equatable {
    enum State: String, Codable { case pending, uploaded, failed }
    var id = UUID()
    var file: String
    var date: Date
    var duration: TimeInterval?
    var bytes: Int64 = 0
    var state: State = .pending
    var uri: String?          // gs://bucket/key or s3://bucket/key once uploaded
    var error: String?
    // transcript (all optional so older history files still decode)
    enum TState: String, Codable { case pending, done, failed }
    var transcript: TState?   // nil = transcription was off for this recording
    var tUploaded: Bool?
    var tError: String?
    var key: String?          // video object key once uploaded
    var speakers: Int?        // people detected in the transcript (including you)
    var title: String?        // optional meeting name
}

struct DayGroup: Identifiable { let id: String; let title: String; let items: [Recording] }

/// Runs the PipTranscribe helper (Parakeet v3 on this Mac) as a short-lived process.
enum Transcriber {
    /// nil = success, otherwise the error text.
    static func run(helper: URL, mic: URL, sys: URL, out: URL, engine: String, languages: [String] = [], indic: String = "", hindiScript: String = "devanagari") async -> String? {
        await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            let p = Process()
            p.executableURL = helper
            p.arguments = ["--mic", mic.path, "--sys", sys.path, "--out", out.path, "--engine", engine, "--models-dir", SpeechModels.dir.path] + (engine == "auto" ? ["--languages", languages.joined(separator: ","), "--indic-model", indic, "--hindi-script", hindiScript] : [])
            p.qualityOfService = .utility
            let err = Pipe(); p.standardError = err
            let out = Pipe(); p.standardOutput = out
            out.fileHandleForReading.readabilityHandler = { h in
                for line in (String(data: h.availableData, encoding: .utf8) ?? "").split(separator: "\n") where line.hasPrefix("tprogress ") {
                    if let f = Double(line.dropFirst(10)) { Task { @MainActor in AppState.shared.transcribeProgress = f } }
                }
            }
            p.terminationHandler = { proc in
                out.fileHandleForReading.readabilityHandler = nil
                let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                c.resume(returning: proc.terminationStatus == 0 ? nil : (msg.isEmpty ? "exit \(proc.terminationStatus)" : String(msg.suffix(300))))
            }
            do { try p.run() } catch { c.resume(returning: "\(error)") }
        }
    }
}

func logLine(_ s: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
    let f = Config.dir.appendingPathComponent("recorder.log")
    if let h = try? FileHandle(forWritingTo: f) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
    else { try? line.write(to: f, atomically: true, encoding: .utf8) }
}

func clock(_ t: TimeInterval) -> String {
    let s = Int(t); return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()
    enum Phase { case idle, starting, recording, saving }

    @Published var phase = Phase.idle
    @Published var elapsed: TimeInterval = 0
    @Published var recordings: [Recording] = []
    @Published var progress: [UUID: Double] = [:]
    @Published var config = Config.load()
    @Published var hasSecret = Keychain.secret() != nil
    @Published var hasAIKey = Keychain.aiKey() != nil
    @Published var notesBusy: Set<UUID> = []          // calls whose notes are being written right now
    @Published var notesError: [UUID: String] = [:]   // last notes problem per call, shown under the button
    @Published var notesVersion = 0                   // bumped when notes change so views redraw
    private var notesCache: [String: Notes] = [:]
    @Published var screenOK = false
    @Published var micOK = false
    @Published var transcribing: UUID?      // recording being transcribed right now
    @Published var transcribeProgress: Double?   // 0...1 while it runs; nil = no figure yet (Parakeet is quick, so it shows a moving bar)
    @Published var toast: String?
    @Published var currentTitle = ""        // optional name for the call being recorded
    var uploadRequested = Set<UUID>()      // calls the user chose to upload by hand (when auto-upload is off)
    @Published var modelDownload: String?   // speech model being downloaded right now
    @Published var modelProgress = 0.0
    @Published var modelError: String?
    @Published var modelTick = 0            // bumped when a download ends so "on this Mac" re-checks
    @Published var renaming: Recording?     // recording whose speakers are being renamed
    @Published var selectedID: UUID?
    @Published var query = ""
    @Published var setupSkipped = UserDefaults.standard.bool(forKey: "setupSkipped")
    var transcriptCache: [String: TFile] = [:]
    private var searchText: [String: String] = [:]

    // created on first recording, so audio/video frameworks stay unloaded while idle
    lazy var recorder: Recorder = {
        let r = Recorder()
        r.onUnexpectedStop = { [weak self] in Task { @MainActor in await self?.stop(reason: "Capture ended unexpectedly (display disconnected or sharing stopped). What was recorded so far has been saved.") } }
        return r
    }()
    /// ~/Movies/Pip Recordings. Older versions used "SkimaRecordings"; that folder is moved over once, nothing is copied or lost.
    let dir: URL = {
        let fm = FileManager.default, movies = fm.urls(for: .moviesDirectory, in: .userDomainMask)[0]
        let d = movies.appendingPathComponent("Pip Recordings"), old = movies.appendingPathComponent("SkimaRecordings")
        if fm.fileExists(atPath: old.path) && !fm.fileExists(atPath: d.path) { try? fm.moveItem(at: old, to: d) }
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private var historyFile: URL { Config.dir.appendingPathComponent("history.json") }
    /// Temporary mic/call-audio tracks used for transcription (deleted once the transcript exists).
    var workDir: URL { dir.appendingPathComponent(".work") }
    /// Finished transcripts (small JSON), kept so replay links and transcript files can be made any time.
    var transcriptDir: URL {
        let d = Config.dir.appendingPathComponent("transcripts")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    var helperURL: URL { Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("PipTranscribe") }
    func stem(_ rec: Recording) -> String { String(rec.file.dropLast(4)) }
    private var current: URL?
    var startedAt: Date?
    private var ticker: Timer?
    private var working = false
    var benchMode = false      // --bench: no alerts, no uploads

    var uploadReady: Bool { !config.bucket.isEmpty && !config.accessKey.isEmpty && hasSecret }
    var isUploading: Bool { !progress.isEmpty }
    func transcriptURL(_ rec: Recording) -> URL { transcriptDir.appendingPathComponent(stem(rec) + ".json") }
    func hasTranscript(_ rec: Recording) -> Bool { FileManager.default.fileExists(atPath: transcriptURL(rec).path) }

    var statusLine: String {
        switch phase {
        case .starting: return Copy.starting
        case .recording: return Copy.listening
        case .saving: return Copy.saving
        case .idle:
            if transcribing != nil { return Copy.writing + "…" }
            if isUploading { return Copy.uploading + "…" }
            let waiting = recordings.filter { $0.state != .uploaded }.count
            if waiting > 0 { return uploadReady ? "\(waiting) call(s) waiting to upload" : "\(waiting) call(s) saved on this Mac" }
            return "Ready"
        }
    }

    private init() {
        recordings = ((try? JSONDecoder().decode([Recording].self, from: Data(contentsOf: historyFile))) ?? [])
        reconcile()
    }

    /// Drop entries whose file vanished before upload; adopt orphan mp4s (e.g. left by a crash).
    private func reconcile() {
        let fm = FileManager.default
        let files = Set(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".mp4") })
        recordings.removeAll { $0.state != .uploaded && !files.contains($0.file) }
        let known = Set(recordings.map(\.file))
        for f in files where !known.contains(f) {
            let url = dir.appendingPathComponent(f)
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            recordings.append(Recording(file: f, date: (attrs?[.modificationDate] as? Date) ?? Date(),
                                        bytes: (attrs?[.size] as? NSNumber)?.int64Value ?? 0))
        }
        recordings.sort { $0.date > $1.date }
        saveHistory()
    }

    func saveHistory() {
        recordings = Array(recordings.prefix(200))
        try? JSONEncoder().encode(recordings).write(to: historyFile)
    }

    // MARK: permissions

    var skipPermissionRefresh = false      // screenshot mode: keep the staged state
    func refreshPermissions() {
        if skipPermissionRefresh { return }
        screenOK = CGPreflightScreenCaptureAccess()
        micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }
    func requestScreen() {
        if !CGRequestScreenCaptureAccess() { openPrivacy("Privacy_ScreenCapture") }
        refreshPermissions()
    }
    func requestMic() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in Task { @MainActor in self.refreshPermissions() } }
        } else { openPrivacy("Privacy_Microphone") }
    }
    func openPrivacy(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }

    // MARK: recording

    func toggle() async {
        if phase == .idle { await start() } else if phase == .recording { await stop() }
    }

    func start() async {
        guard phase == .idle else { return }
        currentTitle = ""
        if config.askConsent {
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Start recording?"
            a.informativeText = "Make sure everyone on the call knows they are being recorded."
            let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
            name.placeholderString = "Meeting name (optional)"
            a.accessoryView = name; a.window.initialFirstResponder = name
            a.addButton(withTitle: "Start recording"); a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
            currentTitle = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        Copy.reroll()
        phase = .starting
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let url = dir.appendingPathComponent(f.string(from: Date()) + ".mp4")
        do {
            let st = String(url.lastPathComponent.dropLast(4))
            let tracks = config.transcribe ? (mic: workDir.appendingPathComponent(st + ".mic.m4a"), sys: workDir.appendingPathComponent(st + ".sys.m4a")) : nil
            try await recorder.start(to: url, tracks: tracks, sharp: config.videoQuality != "light")
            current = url; startedAt = Date(); elapsed = 0; phase = .recording
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in guard let s = self, let t = s.startedAt else { return }; s.elapsed = Date().timeIntervalSince(t) }
            }
            NSApp.dockTile.badgeLabel = "REC"
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
            logLine("started \(url.lastPathComponent)")
        } catch {
            phase = .idle
            logLine("start failed: \(error)")
            refreshPermissions()
            if benchMode { return }
            NSApp.activate(ignoringOtherApps: true)
            let a = NSAlert()
            a.messageText = "Could not start recording"
            a.informativeText = "\(error.localizedDescription)\n\nCheck System Settings → Privacy & Security → Screen Recording and Microphone, then try again."
            a.addButton(withTitle: "Open Screen Recording settings"); a.addButton(withTitle: "OK")
            if a.runModal() == .alertFirstButtonReturn { openPrivacy("Privacy_ScreenCapture") }
        }
    }

    func stop(reason: String? = nil) async {
        guard phase == .recording, let url = current else { return }
        phase = .saving
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        ticker?.invalidate(); ticker = nil
        let began = startedAt ?? Date()
        do { try await recorder.stop() } catch { logLine("stop error: \(error)") }
        current = nil; startedAt = nil
        NSApp.dockTile.badgeLabel = nil
        let bytes = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        recordings.insert(Recording(file: url.lastPathComponent, date: began, duration: Date().timeIntervalSince(began), bytes: bytes,
                                    transcript: config.transcribe ? .pending : nil,
                                    title: currentTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)), at: 0)
        currentTitle = ""
        selectedID = recordings.first?.id
        saveHistory()
        phase = .idle
        logLine("stopped \(url.lastPathComponent) \(bytes) bytes")
        if let reason {
            let a = NSAlert(); a.messageText = "Recording ended"; a.informativeText = reason; a.runModal()
        }
        drain()
    }

    // MARK: pipeline: transcribe on this Mac, then upload video + transcript (sequential, idempotent)

    /// Upload when auto-upload is on, or when the user pressed "Upload now" for this call.
    private func uploadWanted(_ r: Recording) -> Bool { config.autoUpload || uploadRequested.contains(r.id) }

    private func needsWork(_ r: Recording) -> Bool {
        r.transcript == .pending || (uploadWanted(r) && (r.state != .uploaded || (r.transcript == .done && r.tUploaded != true && uploadReady)))
    }

    func uploadNow(_ rec: Recording) { uploadRequested.insert(rec.id); drain() }

    func setTitle(_ rec: Recording, _ t: String) {
        let clean = t.trimmingCharacters(in: .whitespacesAndNewlines)
        update(rec.id) { $0.title = clean.isEmpty ? nil : clean }
        saveHistory()
    }

    func drain() {
        guard !benchMode, !working else { return }
        working = true
        Task { @MainActor in
            defer { working = false }
            var tried = Set<UUID>()
            while let rec = recordings.last(where: { needsWork($0) && !tried.contains($0.id) }) {
                tried.insert(rec.id)
                if dir.appendingPathComponent(rec.file) == current { continue }   // still recording
                await transcribeIfNeeded(rec.id)
                if uploadWanted(rec) { await uploadIfPossible(rec.id) }
                saveHistory()
            }
        }
    }

    private func transcribeIfNeeded(_ id: UUID) async {
        guard let rec = recordings.first(where: { $0.id == id }), rec.transcript == .pending else { return }
        let fm = FileManager.default
        let mic = workDir.appendingPathComponent(stem(rec) + ".mic.m4a"), sys = workDir.appendingPathComponent(stem(rec) + ".sys.m4a")
        guard fm.fileExists(atPath: mic.path) || fm.fileExists(atPath: sys.path) else { update(id) { $0.transcript = nil }; return }   // e.g. recovered after a crash
        guard fm.isExecutableFile(atPath: helperURL.path) else {
            update(id) { $0.transcript = .failed; $0.tError = "Transcriber helper is missing from the app" }
            logLine("transcribe failed: helper missing at \(helperURL.path)"); return
        }
        transcribing = id; transcribeProgress = nil
        let error = await Transcriber.run(helper: helperURL, mic: mic, sys: sys, out: transcriptURL(rec), engine: config.model, languages: config.languages, indic: config.indicModel, hindiScript: config.hindiScript)
        transcribing = nil; transcribeProgress = nil
        if let e = error {
            update(id) { $0.transcript = .failed; $0.tError = e }
            logLine("transcribe failed \(rec.file): \(e)")
        } else {
            transcriptCache[stem(rec)] = nil
            update(id) { $0.transcript = .done; $0.tError = nil }
            if let tf = loadTranscript(rec) { update(id) { $0.speakers = Transcript.speakers(tf).count } }
            if ProcessInfo.processInfo.environment["PIP_KEEP_TRACKS"] == nil { try? fm.removeItem(at: mic); try? fm.removeItem(at: sys) }   // dev aid
            logLine("transcribed \(rec.file)")
            if config.aiAuto, hasAIKey, let r = recordings.first(where: { $0.id == id }) { generateNotes(r) }
        }
    }

    // MARK: AI notes (summary, minutes, action items, title)

    func notesURL(_ rec: Recording) -> URL { transcriptDir.appendingPathComponent(stem(rec) + ".notes.json") }

    func loadNotes(_ rec: Recording) -> Notes? {
        let k = stem(rec)
        if let n = notesCache[k] { return n }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let d = try? Data(contentsOf: notesURL(rec)), let n = try? dec.decode(Notes.self, from: d) else { return nil }
        notesCache[k] = n
        return n
    }

    /// Sends this call's transcript to the user's own OpenAI/OpenRouter account and saves what comes back. Only runs on request or with "automatic" on.
    func generateNotes(_ rec: Recording) {
        guard !notesBusy.contains(rec.id) else { return }
        guard let key = Keychain.aiKey(), !key.isEmpty else { notesError[rec.id] = "Add your OpenAI or OpenRouter key in Settings first."; return }
        guard let tf = loadTranscript(rec) else { return }
        let c = config
        notesBusy.insert(rec.id); notesError[rec.id] = nil
        Task { @MainActor in
            defer { notesBusy.remove(rec.id) }
            do {
                let n = try await NotesAI.generate(tf, provider: c.aiProvider, model: c.aiModel, key: key)
                let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
                try enc.encode(n).write(to: notesURL(rec), options: .atomic)
                notesCache[stem(rec)] = n; notesVersion += 1
                if !n.title.isEmpty { update(rec.id) { if $0.title == nil { $0.title = n.title } }; saveHistory() }   // a name you gave the call is never overwritten
                showToast("Notes ready")
            } catch {
                notesError[rec.id] = error.localizedDescription
                logLine("notes failed for \(rec.file): \(error.localizedDescription)")
                showToast("Couldn't write the notes. Open the call for details.")
            }
        }
    }

    private func objectKey(_ rec: Recording, _ cfg: Config) -> String {
        let prefix = cfg.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        return (prefix.isEmpty ? "" : prefix + "/") + String(rec.file.prefix(10)) + "/" + rec.file
    }

    private func uploadIfPossible(_ id: UUID) async {
        guard uploadReady, let secret = Keychain.secret(), var rec = recordings.first(where: { $0.id == id }) else { return }
        let cfg = config, up = Uploader(cfg: cfg, secret: secret)
        let fm = FileManager.default
        let key = rec.key ?? objectKey(rec, cfg)
        let scheme = cfg.endpoint.contains("googleapis") ? "gs" : "s3"

        // 1) video
        let file = dir.appendingPathComponent(rec.file)
        if rec.state != .uploaded, fm.fileExists(atPath: file.path) {
            progress[id] = 0
            do {
                try await up.upload(file: file, key: key) { p in Task { @MainActor in AppState.shared.progress[id] = p } }
                try? fm.removeItem(at: file)
                update(id) { $0.state = .uploaded; $0.key = key; $0.uri = "\(scheme)://\(cfg.bucket)/\(key)"; $0.error = nil }
                logLine("uploaded \(key)")
            } catch {
                update(id) { $0.state = .failed; $0.error = "\(error)" }
                logLine("upload failed \(key): \(error)")
            }
            progress[id] = nil
        }

        // 2) transcript (json + readable txt) next to the video
        guard let r2 = recordings.first(where: { $0.id == id }), r2.state == .uploaded, r2.transcript == .done, r2.tUploaded != true,
              let vkey = r2.key, let data = try? Data(contentsOf: transcriptURL(r2)),
              let tf = try? JSONDecoder().decode(TFile.self, from: data) else { return }
        rec = r2
        let base = String(vkey.dropLast(4))
        do {
            try await up.put(key: base + ".transcript.json", data: data, contentType: "application/json")
            try await up.put(key: base + ".transcript.txt", data: Data(Transcript.text(tf, title: title(rec)).utf8), contentType: "text/plain; charset=utf-8")
            update(id) { $0.tUploaded = true; $0.tError = nil }
            logLine("uploaded transcript \(base)")
        } catch {
            update(id) { $0.tError = "Transcript upload failed: \(error)" }
            logLine("transcript upload failed \(base): \(error)")
        }
    }

    // MARK: transcript + sharing actions

    func title(_ rec: Recording) -> String {
        let f = DateFormatter(); f.dateFormat = "EEE d MMM yyyy, h:mm a"
        return "Call on " + f.string(from: rec.date)
    }

    /// Loads a recording's transcript (nil if none).
    func loadTranscript(_ rec: Recording) -> TFile? {
        let k = stem(rec)
        if let c = transcriptCache[k] { return c }
        guard let raw = (try? Data(contentsOf: transcriptURL(rec))).flatMap({ try? JSONDecoder().decode(TFile.self, from: $0) }) else { return nil }
        let tf = Transcript.cleaned(raw)   // old and new transcripts alike: no duplicated echo, no word-per-turn fragments
        transcriptCache[k] = tf
        searchText[k] = tf.words.map(\.w).joined(separator: " ").lowercased()
        return tf
    }

    // MARK: library helpers (selection, search, grouping)

    var showSetup: Bool { !(screenOK && micOK) && !setupSkipped }
    func skipSetup() { setupSkipped = true; UserDefaults.standard.set(true, forKey: "setupSkipped") }

    var selected: Recording? { recordings.first(where: { $0.id == selectedID }) ?? recordings.first }

    func matches(_ rec: Recording) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        if rec.title?.lowercased().contains(q) == true { return true }
        _ = loadTranscript(rec)
        return searchText[stem(rec)]?.contains(q) ?? false
    }

    func groups() -> [DayGroup] {
        let cal = Calendar.current
        let f = DateFormatter(); f.dateFormat = "EEE d MMM"
        var order: [String] = [], map: [String: [Recording]] = [:]
        for r in recordings where matches(r) {
            let t = cal.isDateInToday(r.date) ? "Today" : (cal.isDateInYesterday(r.date) ? "Yesterday" : f.string(from: r.date))
            if map[t] == nil { order.append(t) }
            map[t, default: []].append(r)
        }
        return order.map { DayGroup(id: $0, title: $0, items: map[$0]!) }
    }

    func dayTitle(_ rec: Recording) -> String {
        let f = DateFormatter(); f.dateFormat = "EEE d MMM, h:mm a"; return f.string(from: rec.date)
    }
    func timeTitle(_ rec: Recording) -> String {
        let f = DateFormatter(); f.dateFormat = "h:mm a"; return f.string(from: rec.date)
    }
    func humanDuration(_ t: TimeInterval?) -> String? {
        guard let t else { return nil }
        let m = Int((t / 60).rounded())
        return m < 1 ? "under a minute" : "\(m) min"
    }

    /// Saves speaker names ("Speaker 2" -> "Dan"), then re-uploads the transcript so the bucket copy has them too.
    /// `merge`: groups of speakers given the same name. Each group becomes one speaker ("You" wins, else the first), so their lines and icon combine.
    func saveNames(_ rec: Recording, _ names: [String: String], merge: [[String]] = []) {
        guard var tf = loadTranscript(rec) else { return }
        var gone = Set<String>()
        for g in merge {
            let keep = g.contains("You") ? "You" : g[0]
            for i in tf.words.indices where g.contains(tf.words[i].who) { tf.words[i].who = keep }
            gone.formUnion(g.filter { $0 != keep })
        }
        let clean = names.mapValues { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.value.isEmpty && $0.value != $0.key && !gone.contains($0.key) }
        tf.names = clean.isEmpty ? nil : clean
        guard let data = try? JSONEncoder().encode(tf) else { return }
        try? data.write(to: transcriptURL(rec), options: .atomic)
        transcriptCache[stem(rec)] = tf
        update(rec.id) { $0.tUploaded = false }      // makes the pipeline upload the renamed transcript
        saveHistory()
        showToast("Names saved")
        drain()
    }

    func showToast(_ text: String) {
        toast = text
        Task { try? await Task.sleep(nanoseconds: 3_500_000_000); if toast == text { toast = nil } }
    }

    /// Opens the readable transcript (.txt) in the default editor.
    func openTranscript(_ rec: Recording) {
        guard let data = try? Data(contentsOf: transcriptURL(rec)), let tf = try? JSONDecoder().decode(TFile.self, from: data) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(stem(rec) + ".transcript.txt")
        try? Transcript.text(tf, title: title(rec)).write(to: url, atomically: true, encoding: .utf8)
        NSWorkspace.shared.open(url)
    }

    /// Builds a replay page (video + transcript) in your bucket and copies a private link that works for 7 days.
    func copyReplayLink(_ rec: Recording) {
        guard uploadReady, let secret = Keychain.secret(), let key = rec.key, rec.state == .uploaded else {
            showToast("Upload finishes first, then you can share"); return
        }
        let up = Uploader(cfg: config, secret: secret)
        var tf: TFile?
        if let d = try? Data(contentsOf: transcriptURL(rec)) { tf = try? JSONDecoder().decode(TFile.self, from: d) }
        var others: [String] = []
        if let tf { others = Transcript.speakers(tf).filter { $0 != "You" }.map { Transcript.label($0, tf) } }
        let withText = others.isEmpty ? "" : " with " + (others.count > 1 ? others.dropLast().joined(separator: ", ") + " and " + others.last! : others[0])
        let sub = (humanDuration(rec.duration) ?? "A call") + withText
        let html = Transcript.html(title: rec.title ?? dayTitle(rec), subtitle: (rec.title != nil ? dayTitle(rec) + ", " : "") + sub, transcript: tf, videoURL: up.presignedURL(key: key), expires: "This link expires in 7 days", notes: loadNotes(rec))
        let pageKey = String(key.dropLast(4)) + ".replay.html"
        Task { @MainActor in
            do {
                try await up.put(key: pageKey, data: Data(html.utf8), contentType: "text/html; charset=utf-8")
                copy(up.presignedURL(key: pageKey))
                showToast(Copy.linkCopied)
                logLine("replay link created \(pageKey)")
            } catch {
                showToast("Could not create the link. See the log.")
                logLine("replay link failed \(pageKey): \(error)")
            }
        }
    }

    private func update(_ id: UUID, _ f: (inout Recording) -> Void) {
        if let i = recordings.firstIndex(where: { $0.id == id }) { f(&recordings[i]) }
    }

    func retry(_ rec: Recording) {
        update(rec.id) { $0.state = $0.state == .uploaded ? .uploaded : .pending; $0.error = nil; if $0.transcript == .failed { $0.transcript = .pending; $0.tError = nil } }
        drain()
    }
    func reveal(_ rec: Recording) { NSWorkspace.shared.activateFileViewerSelecting([dir.appendingPathComponent(rec.file)]) }
    func localExists(_ rec: Recording) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(rec.file).path) }
    func copy(_ text: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }

    // MARK: settings

    func save(config c: Config, secret: String, aiKey: String = "") {
        c.save()
        if !secret.isEmpty { Keychain.setSecret(secret) }
        if !aiKey.isEmpty { Keychain.setAIKey(aiKey) }
        config = c; hasSecret = Keychain.secret() != nil; hasAIKey = Keychain.aiKey() != nil
        DistributedNotificationCenter.default().postNotificationName(Notification.Name("ai.skima.replay.config"), object: nil, userInfo: nil, deliverImmediately: true)   // the menu bar part re-reads the shortcut
        drain()
    }

    /// nil = success, otherwise a human-readable error.
    func test(_ c: Config, secret: String) async -> String? {
        guard let sec = secret.isEmpty ? Keychain.secret() : secret else { return "Enter the secret key first." }
        guard !c.bucket.isEmpty, !c.accessKey.isEmpty else { return "Bucket and access key are required." }
        let prefix = c.prefix.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let key = (prefix.isEmpty ? "" : prefix + "/") + ".skima-connection-test"
        do { try await Uploader(cfg: c, secret: sec).put(key: key, data: Data("ok".utf8)); return nil }
        catch { return "\(error)" }
    }
}
