// TinyASR (Telegram, Apache-2.0) for Hindi/Hinglish: the Hindi model writes the call, the English model fills the stretches
// it leaves empty. Runs as the bundled `pip-tinyasr` binary; models (about 70 MB) download once from a pinned commit.
import Foundation
import CryptoKit
import WhisperKit

enum TinyASR {
    static let id = "tinyasr"
    private static let base = "https://raw.githubusercontent.com/dkaraush/tinyasr/c2e03f26442ab2e4b9e14c3919a85eede2f86d84/models/"
    private static let files = [
        ("hi-mr-ur.tzf", "5f537351717b1770462a9d5b5c073e02a8f861b7610afcf517f7b7127cff3840"),
        ("en-ru-uk.tzf", "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"),
        ("silero_vad.onnx", "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"),
    ]

    private struct Failure: LocalizedError { let errorDescription: String? }

    /// Makes sure the models are on disk (checksum verified) and returns their folder.
    static func prepare(_ modelsDir: URL?, progress: (Double) -> Void = { _ in }) async throws -> URL {
        let dir = (modelsDir ?? FileManager.default.temporaryDirectory).appendingPathComponent("tinyasr", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (i, (name, sha)) in files.enumerated() {
            let out = dir.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: out.path) {
                let (data, resp) = try await URLSession.shared.data(from: URL(string: base + name + ".gz")!)
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(errorDescription: "Couldn't download the TinyASR model \(name).") }
                guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha else { throw Failure(errorDescription: "The TinyASR model \(name) didn't match its checksum.") }
                let gz = dir.appendingPathComponent(name + ".gz")
                try data.write(to: gz, options: .atomic)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
                p.arguments = ["-f", gz.path]
                try p.run(); p.waitUntilExit()
                guard p.terminationStatus == 0 else { throw Failure(errorDescription: "Couldn't unpack the TinyASR model \(name).") }
            }
            progress(Double(i + 1) / Double(files.count))
        }
        return dir
    }

    private static var binary: URL {
        if let p = ProcessInfo.processInfo.environment["PIP_TINYASR"] { return URL(fileURLWithPath: p) }
        return Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("pip-tinyasr")
    }

    private static func run(_ model: String, _ lang: String, _ dir: URL, _ pcm: URL, who: String, progress: (Double) -> Void) throws -> [Word] {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("tinyasr-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: out) }
        let p = Process(), pipe = Pipe()
        p.executableURL = binary
        p.arguments = [dir.appendingPathComponent(model).path, dir.appendingPathComponent("silero_vad.onnx").path, lang, pcm.path, out.path]
        p.standardOutput = pipe
        try p.run()   // its errors go to our stderr, which the app shows
        while true {
            let chunk = pipe.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            for line in (String(data: chunk, encoding: .utf8) ?? "").split(separator: "\n") where line.hasPrefix("p ") {
                if let f = Double(line.dropFirst(2)) { progress(f) }
            }
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure(errorDescription: "TinyASR stopped with error \(p.terminationStatus).") }
        struct Raw: Decodable { let w: String; let s: Double; let e: Double }
        return try JSONDecoder().decode([Raw].self, from: Data(contentsOf: out)).map { Word(w: $0.w, s: $0.s, e: $0.e, who: who) }
    }

    /// One track: Hindi model first, then English words wherever it wrote nothing for 2.5 s or more.
    static func transcribe(_ path: String, who: String, dir: URL, progress: (Double) -> Void) throws -> ([Word], Double) {
        let samples = AudioProcessor.convertBufferToArray(buffer: try AudioProcessor.loadAudio(fromPath: path))
        let pcm = FileManager.default.temporaryDirectory.appendingPathComponent("tinyasr-\(UUID().uuidString).f32")
        defer { try? FileManager.default.removeItem(at: pcm) }
        try samples.withUnsafeBytes { try Data($0).write(to: pcm) }
        let duration = Double(samples.count) / 16_000
        var words = try run("hi-mr-ur.tzf", "hi", dir, pcm, who: who) { progress($0 * 0.5) }
        let english = try run("en-ru-uk.tzf", "en", dir, pcm, who: who) { progress(0.5 + $0 * 0.5) }
        var gaps: [(Double, Double)] = []; var prev = 0.0
        for w in words.sorted(by: { $0.s < $1.s }) { if w.s - prev > 2.5 { gaps.append((prev, w.s)) }; prev = max(prev, w.e) }
        if duration - prev > 2.5 { gaps.append((prev, .infinity)) }
        words += english.filter { w in gaps.contains { $0.0 <= w.s && w.s < $0.1 } }
        return (words.sorted { $0.s < $1.s }, duration)
    }
}
