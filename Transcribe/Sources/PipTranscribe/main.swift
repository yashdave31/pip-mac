// PipTranscribe: short-lived helper. Transcribes the rep's mic track ("You") and the call's audio track ("Them")
// on this Mac with NVIDIA Parakeet v3 (FluidAudio, Core ML), writes word-level JSON, then exits so all the memory is freed.
//   PipTranscribe --mic mic.m4a --sys sys.m4a --out transcript.json [--no-diarize] [--engine ID] [--models-dir DIR]
//   PipTranscribe --download --engine ID [--models-dir DIR]     (prints "progress 0.42" lines, then exits)
// Engines: parakeet-v3 (default), parakeet-v2 (English), whisper:<variant>[@owner/repo]  (WhisperKit models on Hugging Face)
import Foundation
import FluidAudio
import AVFoundation
import WhisperKit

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

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8)); exit(1)
}

enum Engine {
    case parakeet(AsrModelVersion), whisper(variant: String, repo: String)
    init(_ id: String) {
        if id == "parakeet-v2" { self = .parakeet(.v2) }
        else if id.hasPrefix("whisper:") {
            let rest = String(id.dropFirst("whisper:".count)).split(separator: "@", maxSplits: 1).map(String.init)
            self = .whisper(variant: rest[0], repo: rest.count > 1 ? rest[1] : "argmaxinc/whisperkit-coreml")
        } else { self = .parakeet(.v3) }
    }
    var label: String {
        switch self {
        case .parakeet(let v): return v == .v2 ? "parakeet-tdt-0.6b-v2" : "parakeet-tdt-0.6b-v3"
        case .whisper(let v, _): return "whisper:" + v
        }
    }
}

let engine = Engine(arg("--engine") ?? "parakeet-v3")
let modelsDir = arg("--models-dir").map { URL(fileURLWithPath: $0, isDirectory: true) }
func report(_ f: Double) { print("progress \(f)"); fflush(stdout) }

/// Downloads (or finds) the whisper model folder, reporting progress.
func whisperFolder(_ variant: String, _ repo: String) async throws -> URL {
    try await WhisperKit.download(variant: variant, downloadBase: modelsDir, from: repo) { report($0.fractionCompleted) }
}

if CommandLine.arguments.contains("--download") {
    do {
        switch engine {
        case .parakeet(let v): _ = try await AsrModels.downloadAndLoad(version: v) { report($0.fractionCompleted) }
        case .whisper(let variant, let repo): _ = try await whisperFolder(variant, repo)
        }
        report(1); print("done"); exit(0)
    } catch { fail("download failed: \(error)") }
}

guard let outPath = arg("--out") else { fail("usage: PipTranscribe --mic a.m4a --sys b.m4a --out transcript.json") }
let tracks: [(String?, String)] = [(arg("--mic"), "You"), (arg("--sys"), "Them")]

do {
    print("stage: loading model (first run downloads it once)"); fflush(stdout)
    var transcribeTrack: (String, String) async throws -> ([Word], Double)
    switch engine {
    case .parakeet(let v):
        let models = try await AsrModels.downloadAndLoad(version: v)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        transcribeTrack = { path, who in
            var state = TdtDecoderState.make()
            let r = try await manager.transcribe(URL(fileURLWithPath: path), decoderState: &state)
            return (words(from: r, who: who), r.duration)
        }
    case .whisper(let variant, let repo):
        let folder = try await whisperFolder(variant, repo)
        let pipe = try await WhisperKit(WhisperKitConfig(modelFolder: folder.path, verbose: false, logLevel: .error, prewarm: false, load: true, download: false))
        var lang: String?   // detected on the first (call audio) track, reused for the mic: detecting on a near-silent mic invents languages
        transcribeTrack = { path, who in
            let opts = DecodingOptions(task: .transcribe, language: lang, detectLanguage: lang == nil, wordTimestamps: true)
            let results = try await pipe.transcribe(audioPath: path, decodeOptions: opts)
            if lang == nil, let l = results.first?.language, !l.isEmpty { lang = l }
            let ws = results.flatMap { $0.allWords }.compactMap { t -> Word? in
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
    for (path, who) in tracks.reversed() {   // call audio first: cleaner, and it sets the language for the mic track
        guard let path, FileManager.default.fileExists(atPath: path) else { continue }
        print("stage: transcribing \(who)"); fflush(stdout)
        let (ws, d) = try await transcribeTrack(path, who)
        duration = max(duration, d)
        all += ws
    }
    all.sort { $0.s < $1.s }
    all = dropMicLeak(all, mic: arg("--mic"), sys: arg("--sys"))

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

    let data = try JSONEncoder().encode(Out(engine: engine.label, duration: duration, words: all))
    try data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
    print("done: \(all.count) words"); fflush(stdout)
} catch {
    fail("transcription failed: \(error)")
}
