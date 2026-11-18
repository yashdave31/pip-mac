import SwiftUI

/// The speech models a user can pick. Ids are the helper's engine ids: "parakeet-v3", "parakeet-v2", "whisper:<variant>[@owner/repo]".
struct SpeechModel: Identifiable, Hashable {
    let id: String, name: String, detail: String, size: String
}

enum SpeechModels {
    static let list: [SpeechModel] = [
        .init(id: "parakeet-v3", name: "Parakeet v3", detail: "25 European languages. Fast. The default.", size: "470 MB"),
        .init(id: "parakeet-v2", name: "Parakeet v2", detail: "English only, a little sharper for English.", size: "470 MB"),
        .init(id: "whisper:openai_whisper-tiny", name: "Whisper Tiny", detail: "99 languages. Smallest and quickest, roughest text.", size: "75 MB"),
        .init(id: "whisper:openai_whisper-small_216MB", name: "Whisper Small", detail: "99 languages. Light on memory, good for older Macs.", size: "216 MB"),
        .init(id: "whisper:openai_whisper-large-v3-v20240930_turbo_632MB", name: "Whisper Large v3 Turbo", detail: "99 languages. Best accuracy, slower and heavier.", size: "632 MB"),
        .init(id: "whisper:distil-whisper_distil-large-v3_turbo_600MB", name: "Distil-Whisper Large v3", detail: "English. Close to large accuracy, much faster.", size: "600 MB"),
    ]
    static let custom = "custom"
    static var dir: URL { Config.dir.appendingPathComponent("models") }

    static func isCurated(_ id: String) -> Bool { list.contains { $0.id == id } }
    static func customVariant(_ id: String) -> String { id.hasPrefix("whisper:") && !isCurated(id) ? String(id.dropFirst(8)) : "" }
    static func name(_ id: String) -> String { list.first { $0.id == id }?.name ?? "Whisper \(customVariant(id))" }

    /// Is this model already on disk? (parakeet lives in FluidAudio's cache, whisper in our models folder)
    static func downloaded(_ id: String) -> Bool {
        let fm = FileManager.default
        func has(_ base: URL, _ key: String) -> Bool {
            ((try? fm.contentsOfDirectory(atPath: base.path)) ?? []).contains { $0.contains(key) && !$0.hasPrefix(".") }
        }
        if id.hasPrefix("parakeet") {
            let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FluidAudio/Models")
            return has(base, id == "parakeet-v2" ? "0.6b-v2" : "0.6b-v3")
        }
        guard id.hasPrefix("whisper:") else { return false }
        let rest = String(id.dropFirst(8)).split(separator: "@", maxSplits: 1).map(String.init)
        let repo = rest.count > 1 ? rest[1] : "argmaxinc/whisperkit-coreml"
        let base = dir.appendingPathComponent("models").appendingPathComponent(repo)
        return has(base, rest[0])
    }
}

extension AppState {
    /// Downloads a model with the helper, reporting progress. Safe to call when one is already running (ignored).
    func downloadModel(_ id: String) {
        guard modelDownload == nil else { return }
        let helper = helperURL
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { modelError = "The transcriber helper is missing from the app."; return }
        modelDownload = id; modelProgress = 0; modelError = nil
        let p = Process()
        p.executableURL = helper
        p.arguments = ["--download", "--engine", id, "--models-dir", SpeechModels.dir.path]
        p.qualityOfService = .utility
        let out = Pipe(), err = Pipe(); p.standardOutput = out; p.standardError = err
        out.fileHandleForReading.readabilityHandler = { h in
            let text = String(data: h.availableData, encoding: .utf8) ?? ""
            for line in text.split(separator: "\n") where line.hasPrefix("progress ") {
                if let f = Double(line.dropFirst(9)) { Task { @MainActor in AppState.shared.modelProgress = min(1, max(0, f)) } }
            }
        }
        p.terminationHandler = { proc in
            out.fileHandleForReading.readabilityHandler = nil
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            Task { @MainActor in
                let s = AppState.shared
                s.modelDownload = nil; s.modelTick += 1
                if proc.terminationStatus != 0 {
                    s.modelError = msg.isEmpty ? "Download failed (exit \(proc.terminationStatus))." : String(msg.suffix(200))
                    logLine("model download failed \(id): \(s.modelError ?? "")")
                } else { logLine("model downloaded \(id)") }
            }
        }
        do { try p.run() } catch { modelDownload = nil; modelError = "\(error)" }
    }
}

/// Settings block: pick a model, see whether it's on this Mac, download it, or name any WhisperKit model.
struct ModelSection: View {
    @Binding var model: String
    @ObservedObject var s = AppState.shared
    @State private var custom = ""

    private var picked: String { SpeechModels.isCurated(model) ? model : SpeechModels.custom }
    private var effective: String { picked == SpeechModels.custom ? "whisper:" + custom.trimmingCharacters(in: .whitespaces) : model }
    private var current: SpeechModel? { SpeechModels.list.first { $0.id == model } }

    var body: some View {
        _ = s.modelTick
        let id = effective
        let busy = s.modelDownload == id
        let have = SpeechModels.downloaded(id)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Speech model").font(.system(size: 13, weight: .semibold))
            Picker("", selection: Binding(get: { picked }, set: { v in
                if v == SpeechModels.custom { model = "whisper:" + custom } else { model = v }
            })) {
                ForEach(SpeechModels.list) { Text("\($0.name)  (\($0.size))").tag($0.id) }
                Text("Other Whisper model…").tag(SpeechModels.custom)
            }.labelsHidden().frame(maxWidth: 320, alignment: .leading)
            if picked == SpeechModels.custom {
                TextField("openai_whisper-medium", text: $custom).fieldBox()
                    .onChange(of: custom) { v in model = "whisper:" + v.trimmingCharacters(in: .whitespaces) }
                Text("Any name from huggingface.co/argmaxinc/whisperkit-coreml. To use another repository, write name@owner/repo. Big models need more memory and take longer.")
                    .font(.system(size: 11.5)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
            } else if let c = current {
                Text(c.detail).font(.system(size: 11.5)).foregroundColor(Theme.soft)
            }
            HStack(spacing: 10) {
                if busy {
                    ProgressView(value: s.modelProgress).frame(width: 160)
                    Text("\(Int(s.modelProgress * 100))%").font(.system(size: 12)).foregroundColor(Theme.soft)
                } else if have {
                    Label("On this Mac", systemImage: "checkmark.circle.fill").font(.system(size: 12)).foregroundColor(Theme.green)
                } else {
                    Button("Download") { s.downloadModel(id) }.buttonStyle(SoftButton())
                        .disabled(picked == SpeechModels.custom && custom.trimmingCharacters(in: .whitespaces).isEmpty)
                    Text("Not downloaded yet. Pip also downloads it the first time it is needed.").font(.system(size: 11.5)).foregroundColor(Theme.soft)
                }
            }
            if let e = s.modelError { Text(e).font(.system(size: 11.5)).foregroundColor(Theme.rec).lineLimit(3) }
        }
        .padding(.vertical, 13)
        .onAppear { if !SpeechModels.customVariant(model).isEmpty { custom = SpeechModels.customVariant(model) } }
    }
}
