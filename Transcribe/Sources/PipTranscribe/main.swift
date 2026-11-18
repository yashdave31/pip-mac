// PipTranscribe: short-lived helper. Transcribes the rep's mic track ("You") and the call's audio track ("Them")
// on this Mac with NVIDIA Parakeet v3 (FluidAudio, Core ML), writes word-level JSON, then exits so all the memory is freed.
//   PipTranscribe --mic mic.m4a --sys sys.m4a --out transcript.json [--no-diarize]
import Foundation
import FluidAudio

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

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8)); exit(1)
}

guard let outPath = arg("--out") else { fail("usage: PipTranscribe --mic a.m4a --sys b.m4a --out transcript.json") }
let tracks: [(String?, String)] = [(arg("--mic"), "You"), (arg("--sys"), "Them")]

do {
    print("stage: loading model (first run downloads it once)"); fflush(stdout)
    let models = try await AsrModels.downloadAndLoad(version: .v3)
    let manager = AsrManager(config: .default)
    try await manager.loadModels(models)

    var all: [Word] = []
    var duration = 0.0
    for (path, who) in tracks {
        guard let path, FileManager.default.fileExists(atPath: path) else { continue }
        print("stage: transcribing \(who)"); fflush(stdout)
        var state = TdtDecoderState.make()
        let r = try await manager.transcribe(URL(fileURLWithPath: path), decoderState: &state)
        duration = max(duration, r.duration)
        all += words(from: r, who: who)
    }
    all.sort { $0.s < $1.s }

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

    let data = try JSONEncoder().encode(Out(engine: "parakeet-tdt-0.6b-v3", duration: duration, words: all))
    try data.write(to: URL(fileURLWithPath: outPath), options: .atomic)
    print("done: \(all.count) words"); fflush(stdout)
} catch {
    fail("transcription failed: \(error)")
}
