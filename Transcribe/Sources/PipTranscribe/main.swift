// PipTranscribe: short-lived helper. Transcribes the rep's mic track ("You") and the call's audio track ("Them")
// on this Mac with NVIDIA Parakeet v3 (FluidAudio, Core ML), writes word-level JSON, then exits so all the memory is freed.
//   PipTranscribe --mic mic.m4a --sys sys.m4a --out transcript.json [--no-diarize] [--engine ID] [--models-dir DIR]
//   PipTranscribe --download --engine ID [--models-dir DIR]     (prints "progress 0.42" lines, then exits)
// Engines: parakeet-v3 (default), parakeet-v2 (English), whisper:<variant>[@owner/repo]  (WhisperKit models on Hugging Face)
import Foundation
import FluidAudio
import AVFoundation
import WhisperKit

extension AVAudioFile { var duration: Double { Double(length) / processingFormat.sampleRate } }
struct Word: Codable { var w: String; var s: Double; var e: Double; var who: String }
struct Out: Codable { var engine: String; var duration: Double; var words: [Word] }

func arg(_ name: String) -> String? {
    guard let i = CommandLine.arguments.firstIndex(of: name), i + 1 < CommandLine.arguments.count else { return nil }
    return CommandLine.arguments[i + 1]
}

/// Parakeet emits sub-word tokens; a leading space marks the start of a word. Merge them into timed words.
func words(from r: ASRResult, who: String) -> [Word] {
    guard let tokens = r.tokenTimings, !tokens.isEmpty else {
        return r.text.isEmpty ? [] : [Word(w: r.text, s: 0, e: r.duration, who: who)]
    }
    var out: [Word] = []
    for t in tokens {
        // a token that starts with a space (or the SentencePiece "▁") begins a new word
        let startsWord = t.token.hasPrefix(" ") || t.token.hasPrefix("▁")
        let piece = t.token.replacingOccurrences(of: "▁", with: "").trimmingCharacters(in: .whitespaces)
        if out.isEmpty || startsWord {
            out.append(Word(w: piece, s: t.startTime, e: t.endTime, who: who))
        } else {
            out[out.count - 1].w += piece
            out[out.count - 1].e = t.endTime
        }
    }
    return out.filter { !$0.w.trimmingCharacters(in: .whitespaces).isEmpty }
}


/// Loudness (RMS) of a track in 50 ms frames, read in chunks so a long call never sits in memory as raw samples.
struct Levels {
    var frames: [Float] = []; let step = 0.05
    init?(path: String?) {
        guard let path, let f = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return nil }
        let sr = f.processingFormat.sampleRate, n = AVAudioFrameCount(sr * step)
        guard let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n) else { return nil }
        while f.framePosition < f.length {
            do { try f.read(into: buf, frameCount: n) } catch { break }
            guard buf.frameLength > 0, let ch = buf.floatChannelData?[0] else { break }
            var sum: Float = 0; for i in 0..<Int(buf.frameLength) { sum += ch[i] * ch[i] }
            frames.append((sum / Float(buf.frameLength)).squareRoot())
        }
    }
    func rms(_ s: Double, _ e: Double) -> Float {
        guard !frames.isEmpty else { return 0 }
        let a = max(0, Int(s / step)); guard a < frames.count else { return 0 }
        let b = min(frames.count - 1, max(a, Int(e / step)))
        var sum: Float = 0; for i in a...b { sum += frames[i] * frames[i] }
        return (sum / Float(b - a + 1)).squareRoot()
    }
}

/// Speakers and noise leak into the mic: a near-silent mic, or one far quieter than the call audio at that moment,
/// is not the rep talking. Drop those words so "You" only holds what you said. (Levels measured on real tests:
/// leaked/echo words sat at 0.002-0.008, normal speech into a Mac mic is >= 0.02.)
func dropMicLeak(_ words: [Word], mic: String?, sys: String?) -> [Word] {
    guard let ml = Levels(path: mic) else { return words }
    let sl = Levels(path: sys)
    return words.filter { w in
        guard w.who == "You" else { return true }
        let m = ml.rms(w.s, w.e), c = sl?.rms(w.s, w.e) ?? 0
        if m < 0.01 { return false }
        if c > 0.05, m < 0.03, m < 0.15 * c { return false }
        return true
    }
}

func normWord(_ s: String) -> [Character] { Array(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
func similar(_ a: String, _ b: String) -> Double {
    let x = normWord(a), y = normWord(b)
    if x.isEmpty || y.isEmpty { return 0 }
    if x == y { return 1 }
    var prev = Array(0...y.count)
    for i in 1...x.count {
        var cur = [i] + Array(repeating: 0, count: y.count)
        for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
        prev = cur
    }
    return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
}

/// When the call audio leaks into the mic (speakers, no headphones) the same speech is transcribed on both tracks.
/// For each such pair keep the copy from the track where it is clearly louder: the mic if you are speaking, the call audio otherwise.
/// Also shortens words that the model stretched over silence.
func resolveEcho(_ words: [Word], mic: String?, sys: String?) -> [Word] {
    var w = words
    for i in w.indices { let m = 0.35 + 0.07 * Double(w[i].w.count); if w[i].e - w[i].s > m { w[i].e = w[i].s + m } }
    guard let ml = Levels(path: mic), let sl = Levels(path: sys) else { return w }
    var drop = Set<Int>()
    let theirs = w.indices.filter { w[$0].who != "You" }
    for i in w.indices where w[i].who == "You" {
        for j in theirs where w[j].s < w[i].e + 0.6 && w[j].e > w[i].s - 0.6 && similar(w[i].w, w[j].w) >= 0.6 {
            let m = ml.rms(w[i].s, w[i].e), c = sl.rms(w[j].s, w[j].e)
            if m > 1.5 * c { drop.insert(j) } else { drop.insert(i) }   // you are the loud one, or the call is
            break
        }
    }
    return w.indices.filter { !drop.contains($0) }.map { w[$0] }
}

/// Whisper can loop ("Then? Then? Then? Then?"). Collapse any phrase of 1-6 words repeated 3+ times in a row down to two copies.
func dropLoops(_ words: [Word]) -> [Word] {
    var w = words
    var changed = true
    while changed {
        changed = false
        outer: for n in 1...6 {
            var i = 0
            while i + 3 * n <= w.count {
                let key = w[i..<i + n].map { String(normWord($0.w)) }
                var reps = 1
                while i + (reps + 1) * n <= w.count, w[(i + reps * n)..<(i + (reps + 1) * n)].map({ String(normWord($0.w)) }) == key { reps += 1 }
                if reps >= 3, !key.joined().isEmpty { w.removeSubrange((i + 2 * n)..<(i + reps * n)); changed = true; break outer }
                i += 1
            }
        }
    }
    return w
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8)); exit(1)
}

enum Engine {
    case parakeet(AsrModelVersion), whisper(variant: String, repo: String), tinyasr, auto
    init(_ id: String) {
        if id == "auto" { self = .auto }
        else if id == TinyASR.id { self = .tinyasr }
        else if id == "parakeet-v2" { self = .parakeet(.v2) }
        else if id.hasPrefix("whisper:") {
            let rest = String(id.dropFirst("whisper:".count)).split(separator: "@", maxSplits: 1).map(String.init)
            self = .whisper(variant: rest[0], repo: rest.count > 1 ? rest[1] : "argmaxinc/whisperkit-coreml")
        } else { self = .parakeet(.v3) }
    }
    var label: String {
        switch self {
        case .parakeet(let v): return v == .v2 ? "parakeet-tdt-0.6b-v2" : "parakeet-tdt-0.6b-v3"
        case .whisper(let v, _): return "whisper:" + v
        case .tinyasr: return "tinyasr hi+en"
        case .auto: return "auto"
        }
    }
}

var engine = Engine(arg("--engine") ?? "parakeet-v3")
let modelsDir = arg("--models-dir").map { URL(fileURLWithPath: $0, isDirectory: true) }
/// Length of each piece Whisper decodes on its own. 25 s suits the stock models; the Hinglish fine-tune was trained on short clips. PIP_CHUNK overrides it for tests.
var chunkSeconds: Double = Double(ProcessInfo.processInfo.environment["PIP_CHUNK"] ?? "") ?? 25
func report(_ f: Double) { print("progress \(f)"); fflush(stdout) }
/// Whole-job progress for the app's progress bar: "tprogress 0.42". Whisper reports per 25 s piece; Parakeet is too quick to need it.
var trackProgress: (Double) -> Void = { _ in }
func reportTranscribe(_ f: Double) { print("tprogress \(min(1, max(0, f)))"); fflush(stdout) }

/// Downloads (or finds) the whisper model folder, reporting progress.
func whisperFolder(_ variant: String, _ repo: String) async throws -> URL {
    // Already on disk: use it. WhisperKit.download lists the Hugging Face repo every time, which fails offline even when the files are here.
    if let base = modelsDir {
        let dir = base.appendingPathComponent("models/\(repo)/\(variant)", isDirectory: true)
        let fm = FileManager.default
        if ["AudioEncoder", "TextDecoder", "MelSpectrogram"].allSatisfy({ fm.fileExists(atPath: dir.appendingPathComponent($0 + ".mlmodelc").path) }) { report(1); return dir }
    }
    return try await WhisperKit.download(variant: variant, downloadBase: modelsDir, from: repo) { report($0.fractionCompleted) }
}

/// --detect-language FILE: which language is spoken, per 30 s window (small whisper model). Prints "lang prob" lines. Dev aid and used by Automatic mode.
if let file = arg("--detect-language"), case .whisper(let variant, let repo) = engine {
    do {
        let folder = try await whisperFolder(variant, repo)
        let pipe = try await WhisperKit(WhisperKitConfig(modelFolder: folder.path, computeOptions: computeFromEnv(), verbose: false, logLevel: .error, prewarm: false, load: true, download: false))
        let total = (try? AVAudioFile(forReading: URL(fileURLWithPath: file)))?.duration ?? 0
        var t = 0.0
        while t < max(total, 1) {
            let buf = try AudioProcessor.loadAudio(fromPath: file, startTime: t, endTime: t + 30)
            let r = try await pipe.detectLangauge(audioArray: AudioProcessor.convertBufferToArray(buffer: buf))
            let top = r.langProbs.sorted { $0.value > $1.value }.prefix(3).map { "\($0.key)=\(String(format: "%.2f", $0.value))" }.joined(separator: " ")
            print("window \(Int(t))s: \(top)")
            t += 30
        }
        exit(0)
    } catch { fail("language detection failed: \(error)") }
}

// ---- Automatic mode -----------------------------------------------------------------------------------------------
// Parakeet is fast and excellent for English and 24 other European languages. It cannot do Hindi and most other Indian languages.
// So: if none of the user's languages needs more than Parakeet, use it with no extra work. Otherwise listen to the call with a tiny
// language-ID model (30 s windows) and send Hindi-family calls to a multilingual Whisper model; everything else stays on Parakeet.
let parakeetLangs: Set<String> = ["en","bg","hr","cs","da","nl","et","fi","fr","de","el","hu","it","lv","lt","mt","pl","pt","ro","sk","sl","es","sv","ru","uk"]
let userLangs: [String] = (arg("--languages") ?? "").split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
let defaultIndic = TinyASR.id
let defaultWhisper = "whisper:openai_whisper-large-v3_947MB"   // for other languages, and Hindi in Latin letters   // keeps far more of the Hindi than the Turbo variant did on real calls
let hinglishFill = (variant: "Oriserve_Whisper-Hindi2Hinglish-Prime_889MB", repo: "nitinh/whisperkit-hinglish-coreml")
let hinglishPrompt = "Haan, theek hai. Main bol raha hoon ki yeh feature request wala meeting hai, usme global search discuss karna hai. Okay, let's do that."
var forcedLanguage: String? = arg("--language")
var promptText: String? = arg("--prompt")
let devanagariPrompt = "हाँ, ठीक है। यह feature request वाला meeting है, उसमें global search discuss करना है। Okay, let's do that, फिर देखते हैं।"
let hindiScript = arg("--hindi-script") ?? "devanagari"   // "devanagari" (Hindi in हिंदी, English stays Latin) or "latin" (Hinglish)
var autoNote = ""

func needsMoreThanParakeet() -> Bool { userLangs.contains { !parakeetLangs.contains($0) } }

/// Decides the real engine for this call. Prints "auto: ..." lines the app logs.
func resolveAuto(tracks: [String]) async -> Engine {
    guard needsMoreThanParakeet(), !tracks.isEmpty else { autoNote = "parakeet (your languages)"; return .parakeet(.v3) }
    do {
        let folder = try await whisperFolder("openai_whisper-base", "argmaxinc/whisperkit-coreml")
        let pipe = try await WhisperKit(WhisperKitConfig(modelFolder: folder.path, verbose: false, logLevel: .error, prewarm: false, load: true, download: false))
        // Every track is checked: your Hindi is on the mic even when the other side speaks English.
        var counts: [String: Int] = [:], n = 0, best = -1.0
        for track in tracks {
            let total = (try? AVAudioFile(forReading: URL(fileURLWithPath: track)))?.duration ?? 0
            var c: [String: Int] = [:], k = 0, t = 0.0
            while t < max(total, 1), k < 12 {
                let buf = try AudioProcessor.loadAudio(fromPath: track, startTime: t, endTime: t + 30)
                let samples = AudioProcessor.convertBufferToArray(buffer: buf)
                t += 30
                if (samples.reduce(0) { $0 + $1 * $1 } / Float(max(samples.count, 1))).squareRoot() < 0.003 { continue }   // silence: a language guess on it means nothing
                let r = try await pipe.detectLangauge(audioArray: samples)
                var l = r.language; if l == "ur" { l = "hi" }   // Hindi and Urdu sound the same to a language-ID model; Hinglish gets called either
                c[l, default: 0] += 1; k += 1
            }
            let share = Double(c.filter { !parakeetLangs.contains($0.key) }.values.reduce(0, +)) / Double(max(k, 1))
            if share > best { best = share; counts = c; n = k }
        }
        let other = counts.filter { !parakeetLangs.contains($0.key) }
        let otherShare = Double(other.values.reduce(0, +)) / Double(max(n, 1))
        print("auto: language windows \(counts) other-share \(String(format: "%.2f", otherShare))"); fflush(stdout)
        guard otherShare >= 0.3, let dom = other.max(by: { $0.value < $1.value })?.key else { autoNote = "parakeet (language: mostly English/European)"; return .parakeet(.v3) }
        // Hindi (and Hinglish): ask the multilingual model for English and show it the style, so Hindi comes out in Latin letters and English stays English.
        if dom == "hi" {
            if hindiScript == "latin" { if forcedLanguage == nil { forcedLanguage = "en" }; if promptText == nil { promptText = hinglishPrompt } }
            else { if forcedLanguage == nil { forcedLanguage = "hi" }; if promptText == nil { promptText = devanagariPrompt } }   // mixed-script prompt: Hindi in Devanagari, English words stay English
        }
        else if forcedLanguage == nil { forcedLanguage = dom }
        autoNote = "whisper (language: \(dom))"
        var id = arg("--indic-model") ?? defaultIndic
        if id == TinyASR.id && (dom != "hi" || hindiScript == "latin") { id = defaultWhisper }   // TinyASR here does Hindi, written in Devanagari
        if id == TinyASR.id { autoNote = "tinyasr (language: hi)" }
        return Engine(id)
    } catch {
        print("auto: language check failed (\(error)); using parakeet"); autoNote = "parakeet (language check failed)"; return .parakeet(.v3)
    }
}

if CommandLine.arguments.contains("--download") {
    do {
        switch engine {
        case .parakeet(let v): _ = try await AsrModels.downloadAndLoad(version: v) { report($0.fractionCompleted) }
        case .whisper(let variant, let repo): _ = try await whisperFolder(variant, repo)
        case .tinyasr: _ = try await TinyASR.prepare(modelsDir) { report($0) }
        case .auto:
            _ = try await AsrModels.downloadAndLoad(version: .v3) { report($0.fractionCompleted * 0.4) }
            if needsMoreThanParakeet() {
                _ = try await whisperFolder("openai_whisper-base", "argmaxinc/whisperkit-coreml")
                let indic = Engine(arg("--indic-model") ?? defaultIndic)
                if case .whisper(let v, let r) = indic { _ = try await whisperFolder(v, r) }
                if case .tinyasr = indic {
                    _ = try await TinyASR.prepare(modelsDir)
                    if userLangs.contains(where: { $0 != "hi" && !parakeetLangs.contains($0) }) || hindiScript == "latin", case .whisper(let v, let r) = Engine(defaultWhisper) { _ = try await whisperFolder(v, r) }
                }
            }
        }
        report(1); print("done"); exit(0)
    } catch { fail("download failed: \(error)") }
}

guard let outPath = arg("--out") else { fail("usage: PipTranscribe --mic a.m4a --sys b.m4a --out transcript.json") }
let tracks: [(String?, String)] = [(arg("--mic"), "You"), (arg("--sys"), "Them")]

do {
    if case .auto = engine { engine = await resolveAuto(tracks: [arg("--sys"), arg("--mic")].compactMap { $0 }.filter { FileManager.default.fileExists(atPath: $0) }) }
    func attempt(_ e: Engine, _ hintLang: String?, _ hintPrompt: String?) async throws -> ([Word], Double) {
        print("stage: loading model (first run downloads it once)"); fflush(stdout)
        var transcribeTrack: (String, String) async throws -> ([Word], Double)
        switch e {
        case .parakeet, .auto:
            var v = AsrModelVersion.v3; if case .parakeet(let pv) = e { v = pv }
            let models = try await AsrModels.downloadAndLoad(version: v)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            transcribeTrack = { path, who in
                var state = TdtDecoderState.make()
                let r = try await manager.transcribe(URL(fileURLWithPath: path), decoderState: &state)
                return (words(from: r, who: who), r.duration)
            }
        case .tinyasr:
            let dir = try await TinyASR.prepare(modelsDir)
            transcribeTrack = { path, who in try TinyASR.transcribe(path, who: who, dir: dir) { trackProgress($0) } }
        case .whisper(let variant, let repo):
            let folder = try await whisperFolder(variant, repo)
            let pipe = try await WhisperKit(WhisperKitConfig(modelFolder: folder.path, verbose: false, logLevel: .error, prewarm: false, load: true, download: false))
            var lang: String?   // detected on the first (call audio) track, reused for the mic: detecting on a near-silent mic invents languages
            transcribeTrack = { path, who in
                // --language forces a language; --prompt shows the model the style to write in (e.g. romanized Hinglish).
                let forced = hintLang
                var promptTokens: [Int]? = nil
                if let text = hintPrompt, let tok = pipe.tokenizer {
                    promptTokens = tok.encode(text: " " + text).filter { $0 < tok.specialTokens.specialTokenBegin }
                }
                let use = forced ?? lang
                let opts = DecodingOptions(task: .transcribe, language: use, detectLanguage: use == nil, wordTimestamps: true, promptTokens: promptTokens)
                // Our own 25 s pieces, each decoded on its own: when Whisper stumbles on one stretch (it sometimes returns nothing for
                // mixed-language speech) the rest of the call is not lost, and word times stay anchored to the real clock.
                let total = (try? AVAudioFile(forReading: URL(fileURLWithPath: path)))?.duration ?? 0
                var timings: [(word: String, start: Float, end: Float)] = []
                var t0 = 0.0
                while t0 < max(total, 0.1) {
                    let buf = try AudioProcessor.loadAudio(fromPath: path, startTime: t0, endTime: min(t0 + chunkSeconds, total))
                    let piece = AudioProcessor.convertBufferToArray(buffer: buf)
                    if piece.count > 8_000 {   // skip slivers under 0.5 s
                        var r = try await pipe.transcribe(audioArray: piece, decodeOptions: opts)
                        // Audible speech but nothing written: Whisper's "no speech" shortcut misfired. Retry this piece with it off, then without the hint.
                        let level = (piece.reduce(0) { $0 + $1 * $1 } / Float(piece.count)).squareRoot()
                        func spoken(_ x: [TranscriptionResult]) -> Bool {
                            x.flatMap { $0.segments }.contains { !$0.text.replacingOccurrences(of: "<\\|[^|]*\\|>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        }
                        if !spoken(r), level > 0.008 {
                            var o2 = opts; o2.noSpeechThreshold = nil; o2.logProbThreshold = nil
                            r = try await pipe.transcribe(audioArray: piece, decodeOptions: o2)
                            if !spoken(r) {
                                var o3 = o2; o3.promptTokens = nil; o3.language = nil; o3.detectLanguage = true
                                r = try await pipe.transcribe(audioArray: piece, decodeOptions: o3)
                            }
                        }
                        if lang == nil, let l = r.first?.language, !l.isEmpty { lang = l }
                        // Whisper's per-word times collapse (several words at the same instant) but its segment times are sound:
                        // spread each segment's words across the segment, in proportion to word length.
                        if ProcessInfo.processInfo.environment["PIP_DEBUG"] != nil { print("chunk \(Int(t0))s: segments=\(r.flatMap { $0.segments }.count) level=\(level) lang=\(r.first?.language ?? "?") text=\(r.flatMap { $0.segments }.map(\.text).joined().prefix(90))"); fflush(stdout) }
                        for seg in r.flatMap({ $0.segments }) {
                            let clean = seg.text.replacingOccurrences(of: "<\\|[^|]*\\|>", with: " ", options: .regularExpression)   // Whisper timing/special markers
                            let parts = clean.replacingOccurrences(of: "\u{FFFD}", with: "").split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)   // drop broken-character marks from chunk edges
                            guard !parts.isEmpty else { continue }
                            let a = Double(seg.start) + t0, b = max(Double(seg.end) + t0, a + 0.2)
                            let weights = parts.map { Double(max($0.count, 1)) }, sum = weights.reduce(0, +)
                            var at = a
                            for (k, wd) in parts.enumerated() {
                                let d = (b - a) * weights[k] / sum
                                timings.append((wd, Float(at), Float(at + d))); at += d
                            }
                        }
                    }
                    t0 += chunkSeconds
                    trackProgress(t0 / max(total, 0.1))
                }
                let ws = timings.compactMap { t -> Word? in
                    let text = t.word.trimmingCharacters(in: .whitespaces)
                    // whisper also emits markers like [BLANK_AUDIO] or (music); they are not speech
                    if text.hasPrefix("[") || text.hasSuffix("]") || text.hasPrefix("_") || (text.hasPrefix("(") && text.hasSuffix(")")) { return nil }
                    return text.isEmpty ? nil : Word(w: text, s: Double(t.start), e: Double(t.end), who: who)
                }
                return (ws, ws.map(\.e).max() ?? 0)
            }
        }

        var all: [Word] = []
        var duration = 0.0
        let present = tracks.filter { $0.0 != nil && FileManager.default.fileExists(atPath: $0.0!) }.count
        var done = 0
        for (path, who) in tracks.reversed() {   // call audio first: cleaner, and it sets the language for the mic track
            guard let path, FileManager.default.fileExists(atPath: path) else { continue }
            print("stage: transcribing \(who)"); fflush(stdout)
            let base = done; trackProgress = { reportTranscribe((Double(base) + $0) / Double(present)) }
            defer { done += 1 }
            let (ws, d) = try await transcribeTrack(path, who)
            duration = max(duration, d)
            all += ws
        }
        return (all, duration)
    }
    let wasAuto: Bool = { if case .auto = Engine(arg("--engine") ?? "") { return true }; return false }()
    let audioSeconds = tracks.compactMap { $0.0 }.compactMap { try? AVAudioFile(forReading: URL(fileURLWithPath: $0)).duration }.max() ?? 0
    var (all, duration) = try await attempt(engine, forcedLanguage, promptText)

    // Safety net for Automatic: Whisper sometimes returns almost nothing on short mixed-language audio. Retry without the style hint, then fall back to Parakeet.
    func thin(_ n: Int) -> Bool { Double(n) < 0.3 * max(audioSeconds, 10) }
    if wasAuto, case .whisper = engine, thin(all.count) {
        print("auto: whisper result too thin (\(all.count) words); retrying without the style hint"); fflush(stdout)
        var retry = try await attempt(engine, nil, nil)
        if thin(retry.0.count) {
            print("auto: still thin; falling back to parakeet"); fflush(stdout)
            autoNote += ", fell back to parakeet"
            engine = .parakeet(.v3)
            retry = try await attempt(.parakeet(.v3), nil, nil)
        } else { autoNote += ", retried without hint" }
        (all, duration) = retry
    }
    // Hinglish gap-fill: large-v3 skips stretches of fast code-mixed speech. A Hinglish fine-tune (short 6 s pieces) hears those stretches,
    // so wherever large-v3 wrote nothing for 2.5 s+ on a track, take that model's words. large-v3 text is never replaced. Never fatal.
    // Skipped offline-less (model not on disk and no network) and with PIP_NO_FILL=1.
    if wasAuto, case .whisper(let v, _) = engine, v != hinglishFill.variant, hindiScript == "latin", forcedLanguage == "en",
       ProcessInfo.processInfo.environment["PIP_NO_FILL"] == nil {
        do {
            print("stage: filling gaps with the Hinglish model"); fflush(stdout)
            let saved = chunkSeconds; chunkSeconds = 6; defer { chunkSeconds = saved }
            let (fill, _) = try await attempt(.whisper(variant: hinglishFill.variant, repo: hinglishFill.repo), "en", hinglishPrompt)
            var added = 0
            for who in Set(all.map { $0.who }) {
                let mine = all.filter { $0.who == who }.sorted { $0.s < $1.s }
                var gaps: [(Double, Double)] = []; var prev = 0.0
                for w in mine { if w.s - prev > 2.5 { gaps.append((prev, w.s)) }; prev = max(prev, w.e) }
                if audioSeconds - prev > 2.5 { gaps.append((prev, .infinity)) }
                for w in fill where w.who == who && normWord(w.w).count > 0 && String(normWord(w.w)) != "nan" && gaps.contains(where: { $0.0 <= w.s && w.s < $0.1 }) { all.append(w); added += 1 }
            }
            autoNote += ", +\(added) words from Hinglish model"
            print("hinglish fill: +\(added) words"); fflush(stdout)
        } catch { print("hinglish fill skipped: \(error)"); fflush(stdout) }
    }
    all.sort { $0.s < $1.s }
    all = dropLoops(all)
    all = dropMicLeak(all, mic: arg("--mic"), sys: arg("--sys"))
    all = resolveEcho(all, mic: arg("--mic"), sys: arg("--sys"))

    // Split "Them" into Speaker 1, 2, 3... (who spoke when). Never fatal: on any problem the words stay "Them".
    if let sysPath = arg("--sys"), FileManager.default.fileExists(atPath: sysPath), !CommandLine.arguments.contains("--no-diarize") {
        do {
            print("stage: separating speakers"); fflush(stdout)
            let diarizer = OfflineDiarizerManager()
            try await diarizer.prepareModels()
            let segs = try await diarizer.process(URL(fileURLWithPath: sysPath)).segments
            var order: [String] = []
            for i in all.indices where all[i].who == "Them" {
                let mid = Float((all[i].s + all[i].e) / 2)
                let seg = segs.first(where: { $0.startTimeSeconds <= mid && mid <= $0.endTimeSeconds })
                    ?? segs.min(by: { abs(mid - ($0.startTimeSeconds + $0.endTimeSeconds) / 2) < abs(mid - ($1.startTimeSeconds + $1.endTimeSeconds) / 2) })
                guard let seg else { continue }
                if !order.contains(seg.speakerId) { order.append(seg.speakerId) }
                all[i].who = "Speaker \(order.firstIndex(of: seg.speakerId)! + 1)"
            }
            if order.count <= 1 { for i in all.indices where all[i].who.hasPrefix("Speaker") { all[i].who = "Them" } }
            print("speakers on the call audio: \(order.count)"); fflush(stdout)
        } catch {
            FileHandle.standardError.write(Data("speaker separation skipped: \(error)\n".utf8))
        }
    }

    let data = try JSONEncoder().encode(Out(engine: autoNote.isEmpty ? engine.label : "auto: " + engine.label + " [" + autoNote + "]", duration: duration, words: all))
    try data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
    print("done: \(all.count) words"); fflush(stdout)
} catch {
    fail("transcription failed: \(error)")
}

/// Dev aid for speed tests: PIP_COMPUTE=gpu|all|ane picks the chips Whisper runs on. Unset = WhisperKit defaults (GPU mel, Neural Engine encoder and decoder).
func computeFromEnv() -> ModelComputeOptions? {
    switch ProcessInfo.processInfo.environment["PIP_COMPUTE"] {
    case "gpu": return ModelComputeOptions(melCompute: .cpuAndGPU, audioEncoderCompute: .cpuAndGPU, textDecoderCompute: .cpuAndGPU)
    case "all": return ModelComputeOptions(melCompute: .all, audioEncoderCompute: .all, textDecoderCompute: .all)
    default: return nil
    }
}
