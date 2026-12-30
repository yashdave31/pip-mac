import SwiftUI

/// The speech models a user can pick. Ids are the helper's engine ids: "parakeet-v3", "parakeet-v2", "whisper:<variant>[@owner/repo]".
struct SpeechModel: Identifiable, Hashable {
    let id: String, name: String, detail: String, size: String
}

enum SpeechModels {
    static let list: [SpeechModel] = [
        .init(id: "auto", name: "Automatic", detail: "Parakeet for English and European languages, a multilingual Whisper model for Hindi and other languages. Uses the languages you add below.", size: "470 MB, more for added languages"),
        .init(id: "parakeet-v3", name: "Parakeet v3", detail: "25 European languages. Fast. The default.", size: "470 MB"),
        .init(id: "parakeet-v2", name: "Parakeet v2", detail: "English only, a little sharper for English.", size: "470 MB"),
        .init(id: "whisper:openai_whisper-tiny", name: "Whisper Tiny", detail: "99 languages. Smallest and quickest, roughest text.", size: "75 MB"),
        .init(id: "whisper:openai_whisper-small_216MB", name: "Whisper Small", detail: "99 languages. Light on memory, good for older Macs.", size: "216 MB"),
        .init(id: "whisper:openai_whisper-large-v3-v20240930_turbo_632MB", name: "Whisper Large v3 Turbo", detail: "99 languages. Best accuracy, slower and heavier.", size: "632 MB"),
        .init(id: "whisper:distil-whisper_distil-large-v3_turbo_600MB", name: "Distil-Whisper Large v3", detail: "English. Close to large accuracy, much faster.", size: "600 MB"),
    ]
    static let custom = "custom"

    /// Languages Parakeet handles (everything else goes to Whisper in Automatic mode).
    static let parakeetLanguages: Set<String> = ["en","bg","hr","cs","da","nl","et","fi","fr","de","el","hu","it","lv","lt","mt","pl","pt","ro","sk","sl","es","sv","ru","uk"]

    /// Whisper's languages by code. Indian languages first, because that's who asked for this.
    static let languages: [(code: String, name: String)] = [
        ("en","English"),("hi","Hindi"),("bn","Bengali"),("ta","Tamil"),("te","Telugu"),("mr","Marathi"),("gu","Gujarati"),("kn","Kannada"),
        ("ml","Malayalam"),("pa","Punjabi"),("ur","Urdu"),("ne","Nepali"),("as","Assamese"),("sa","Sanskrit"),("sd","Sindhi"),
        ("ar","Arabic"),("zh","Chinese"),("ja","Japanese"),("ko","Korean"),("id","Indonesian"),("ms","Malay"),("th","Thai"),("vi","Vietnamese"),
        ("tl","Tagalog"),("tr","Turkish"),("fa","Persian"),("he","Hebrew"),("sw","Swahili"),("af","Afrikaans"),("az","Azerbaijani"),("be","Belarusian"),
        ("bs","Bosnian"),("ca","Catalan"),("cy","Welsh"),("eu","Basque"),("gl","Galician"),("hy","Armenian"),("is","Icelandic"),("ka","Georgian"),
        ("kk","Kazakh"),("mk","Macedonian"),("mn","Mongolian"),("no","Norwegian"),("sr","Serbian"),("sq","Albanian"),("uz","Uzbek"),
        ("bg","Bulgarian"),("hr","Croatian"),("cs","Czech"),("da","Danish"),("nl","Dutch"),("et","Estonian"),("fi","Finnish"),("fr","French"),
        ("de","German"),("el","Greek"),("hu","Hungarian"),("it","Italian"),("lv","Latvian"),("lt","Lithuanian"),("mt","Maltese"),("pl","Polish"),
        ("pt","Portuguese"),("ro","Romanian"),("sk","Slovak"),("sl","Slovenian"),("es","Spanish"),("sv","Swedish"),("ru","Russian"),("uk","Ukrainian"),
    ]
    static func languageName(_ code: String) -> String { languages.first { $0.code == code }?.name ?? code }
    /// Which engine Automatic uses for a language.
    static func engineFor(_ code: String) -> String { parakeetLanguages.contains(code) ? "Parakeet (on this Mac)" : code == "hi" ? "TinyASR or Whisper (on this Mac)" : "Whisper (on this Mac)" }

    /// Choices for "model for other languages".
    static let indicChoices: [SpeechModel] = [
        .init(id: "tinyasr", name: "TinyASR (Hindi + English)", detail: "Best on Hinglish in our tests, and very fast. Writes Hindi in Devanagari; with Latin letters chosen, Whisper is used instead. The default.", size: "70 MB"),
        .init(id: "whisper:openai_whisper-large-v3_947MB", name: "Whisper Large v3", detail: "Keeps the most Hindi. Slower: about as long as the call itself.", size: "947 MB"),
        .init(id: "whisper:openai_whisper-large-v3-v20240930_turbo_632MB", name: "Whisper Large v3 Turbo", detail: "Faster and smaller, but skips some Hindi.", size: "632 MB"),
        .init(id: "whisper:openai_whisper-small_216MB", name: "Whisper Small", detail: "Lighter and quicker, rougher on Hindi.", size: "216 MB"),
        .init(id: "whisper:Oriserve_Whisper-Hindi2Hinglish-Prime_889MB@nitinh/whisperkit-hinglish-coreml", name: "Hinglish fine-tune (experimental)", detail: "Tuned for Hindi written in Latin letters. Can repeat itself and skip stretches.", size: "889 MB"),
    ]
    static var dir: URL { Config.dir.appendingPathComponent("models") }

    static func isCurated(_ id: String) -> Bool { list.contains { $0.id == id } }
    static func customVariant(_ id: String) -> String { id.hasPrefix("whisper:") && !isCurated(id) ? String(id.dropFirst(8)) : "" }
    static func name(_ id: String) -> String { list.first { $0.id == id }?.name ?? indicChoices.first { $0.id == id }?.name ?? "Whisper \(customVariant(id))" }

    /// Is this model already on disk? (parakeet lives in FluidAudio's cache, whisper in our models folder)
    static func downloaded(_ id: String, languages: [String]? = nil, indic: String? = nil) -> Bool {
        let fm = FileManager.default
        func has(_ base: URL, _ key: String) -> Bool {
            ((try? fm.contentsOfDirectory(atPath: base.path)) ?? []).contains { $0.contains(key) && !$0.hasPrefix(".") }
        }
        if id == "auto" {
            let cfg = Config.load()   // saved settings; the editor passes its unsaved languages in
            let langs = languages ?? cfg.languages, ind = indic ?? cfg.indicModel
            let needMore = langs.contains { !parakeetLanguages.contains($0) }
            return downloaded("parakeet-v3") && (!needMore || (downloaded("whisper:openai_whisper-base") && downloaded(ind)))
        }
        if id.hasPrefix("parakeet") {
            let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FluidAudio/Models")
            return has(base, id == "parakeet-v2" ? "0.6b-v2" : "0.6b-v3")
        }
        if id == "tinyasr" { return ["hi-mr-ur.tzf", "en-ru-uk.tzf", "silero_vad.onnx"].allSatisfy { fm.fileExists(atPath: dir.appendingPathComponent("tinyasr/" + $0).path) } }
        guard id.hasPrefix("whisper:") else { return false }
        let rest = String(id.dropFirst(8)).split(separator: "@", maxSplits: 1).map(String.init)
        let repo = rest.count > 1 ? rest[1] : "argmaxinc/whisperkit-coreml"
        let base = dir.appendingPathComponent("models").appendingPathComponent(repo)
        return has(base, rest[0])
    }
}

extension AppState {
    /// Downloads a model with the helper, reporting progress. Safe to call when one is already running (ignored).
    func downloadModel(_ id: String, languages: [String]? = nil, indic: String? = nil) {
        guard modelDownload == nil else { return }
        let helper = helperURL
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { modelError = "The transcriber helper is missing from the app."; return }
        modelDownload = id; modelProgress = 0; modelError = nil
        let p = Process()
        p.executableURL = helper
        p.arguments = ["--download", "--engine", id, "--models-dir", SpeechModels.dir.path] + (id == "auto" ? ["--languages", (languages ?? config.languages).joined(separator: ","), "--indic-model", indic ?? config.indicModel, "--hindi-script", config.hindiScript] : [])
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
    var languages: [String]? = nil      // languages being edited (Automatic downloads what these need)
    var indic: String? = nil
    @ObservedObject var s = AppState.shared
    @State private var custom = ""

    private var picked: String { SpeechModels.isCurated(model) ? model : SpeechModels.custom }
    private var effective: String { picked == SpeechModels.custom ? "whisper:" + custom.trimmingCharacters(in: .whitespaces) : model }
    private var current: SpeechModel? { SpeechModels.list.first { $0.id == model } }

    var body: some View {
        _ = s.modelTick
        let id = effective
        let busy = s.modelDownload == id
        let have = SpeechModels.downloaded(id, languages: languages, indic: indic)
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
                    Button("Download") { s.downloadModel(id, languages: languages, indic: indic) }.buttonStyle(SoftButton())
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
