import SwiftUI

extension View {
    /// Text input look: warm white field, 10pt corners, hairline border.
    func fieldBox() -> some View {
        self.textFieldStyle(.plain).font(.system(size: 13))
            .padding(.horizontal, 11).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
}

// MARK: settings

struct SettingsView: View {
    let close: () -> Void
    @ObservedObject var s = AppState.shared

    enum Provider: String { case gcs, s3, other }

    @State private var provider = Provider.gcs
    @State private var endpoint = ""
    @State private var region = ""
    @State private var bucket = ""
    @State private var prefix = ""
    @State private var access = ""
    @State private var secret = ""
    @State private var ask = true
    @State private var transcribe = true
    @State private var offerCalls = true
    @State private var model = "parakeet-v3"
    @State private var autoUpload = true
    @State private var videoQuality = "sharp"
    @State private var languages = ["en"]
    @State private var indicModel = "whisper:openai_whisper-large-v3_947MB"
    @State private var hindiScript = "devanagari"
    @State private var hkKey = 15
    @State private var hkMods = 6144
    @State private var hkLabel = "⌃⌥R"
    @State private var aiProvider = "openai"
    @State private var aiModel = "gpt-4o-mini"
    @State private var aiKey = ""
    @State private var aiAuto = false
    @State private var aiModels: [String] = []      // the provider's own list, once loaded
    @State private var aiModelsNote: String?
    @State private var aiLoading = false
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?

    private func heading(_ t: String, _ sub: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(t).font(.system(size: 15, weight: .semibold))
            if let sub { Text(sub).font(.system(size: 12)).foregroundColor(Theme.soft) }
        }.padding(.bottom, 6)
    }

    /// Save stays available without a bucket (preferences only). With a bucket, key and secret must all be there.
    private var canSave: Bool {
        let noUpload = bucket.isEmpty && access.isEmpty && secret.isEmpty
        return noUpload || (!bucket.isEmpty && !access.isEmpty && (!secret.isEmpty || s.hasSecret))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Tile(symbol: "slider.horizontal.3", tint: Theme.green, bg: Theme.tint, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Settings").font(.system(size: 21, weight: .semibold)).tracking(-0.5)
                    Text("How Pip behaves, and where your calls go.").font(.system(size: 12)).foregroundColor(Theme.soft)
                }
                Spacer()
            }.padding(.horizontal, 30).padding(.top, 26)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    // ---------- Preferences
                    heading("Preferences")
                    ToggleRow(title: "Ask before each recording", detail: "A nudge to tell everyone they're being recorded.", isOn: $ask)
                    ToggleRow(title: "Transcribe calls on this Mac", detail: "Speech turns into text right here on your Mac.", isOn: $transcribe)
                    ToggleRow(title: "Offer to start and stop with calls", detail: "A small prompt appears when Zoom, Teams, Meet or Slack grabs your mic, and again when the call ends so you can stop.", isOn: $offerCalls)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Recording shortcut").font(.system(size: 13, weight: .semibold))
                        Text("Press it from anywhere to start or stop. Click the box, then press the keys you want.").font(.system(size: 11.5)).foregroundColor(Theme.soft)
                        HotkeyRecorder(key: $hkKey, mods: $hkMods, label: $hkLabel).padding(.top, 4)
                    }.padding(.vertical, 13)

                    Rectangle().fill(Theme.line2).frame(height: 1).padding(.vertical, 14)

                    // ---------- Upload settings
                    heading("Upload settings", "Recordings and transcripts land in your own bucket.")
                    Labeled(label: "Provider") {
                        Segmented(options: [(Provider.gcs, "Google Cloud Storage"), (Provider.s3, "Amazon S3"), (Provider.other, "Other")], selection: $provider)
                            .onChange(of: provider) { p in
                                if p == .gcs { endpoint = "storage.googleapis.com"; region = "auto" }
                                if p == .s3 { endpoint = "s3.amazonaws.com"; if region == "auto" || region.isEmpty { region = "us-east-1" } }
                            }
                    }
                    if provider == .other {
                        HStack(spacing: 18) {
                            Labeled(label: "Endpoint") { TextField("", text: $endpoint).fieldBox() }
                            Labeled(label: "Region") { TextField("", text: $region).fieldBox() }
                        }.padding(.top, 16)
                    } else if provider == .s3 {
                        Labeled(label: "Region") { TextField("us-east-1", text: $region).fieldBox() }.padding(.top, 16)
                    }
                    HStack(alignment: .top, spacing: 18) {
                        Labeled(label: "Bucket") { TextField("", text: $bucket).fieldBox() }
                        Labeled(label: "Folder") { TextField("recordings", text: $prefix).fieldBox() }
                    }.padding(.top, 16)
                    HStack(alignment: .top, spacing: 18) {
                        Labeled(label: "Access key ID") { TextField("", text: $access).fieldBox() }
                        Labeled(label: "Secret") { SecureField(s.hasSecret ? "Saved in your Keychain" : "", text: $secret).textFieldStyle(.plain).fieldBox() }
                    }.padding(.top, 16)
                    Text(provider == .gcs
                         ? "Make an HMAC key in Cloud Storage (Settings, then Interoperability). Let it create objects and nothing else. The secret stays in your Keychain."
                         : "Use an access key that can only write (PutObject) to this folder. The secret stays in your Keychain.")
                        .font(.system(size: 11.5)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true).padding(.top, 10)

                    ToggleRow(title: "Upload automatically", detail: "Right after a call is written down, it goes straight to your bucket. Turn off to send calls by hand with \"Upload now\".", isOn: $autoUpload).padding(.top, 8)

                    if let r = result {
                        HStack(spacing: 9) {
                            Image(systemName: r.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            Text(r.text).font(.system(size: 12.5, weight: .semibold)).lineLimit(3)
                        }
                        .foregroundColor(r.ok ? Theme.greenDeep : Theme.amber)
                        .padding(.horizontal, 14).padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(r.ok ? Theme.tint : Theme.amberTint)).padding(.top, 8)
                    }

                    Rectangle().fill(Theme.line2).frame(height: 1).padding(.vertical, 14)

                    // ---------- AI notes
                    heading("AI notes", "A summary, minutes and action items for each person, written from the transcript. Optional.")
                    Labeled(label: "Provider") {
                        Segmented(options: [("openai", "OpenAI"), ("openrouter", "OpenRouter")], selection: $aiProvider)
                            .onChange(of: aiProvider) { p in
                                if p == "openrouter" && aiModel == "gpt-4o-mini" { aiModel = "openai/gpt-4o-mini" }
                                if p == "openai" && aiModel == "openai/gpt-4o-mini" { aiModel = "gpt-4o-mini" }
                                loadModels()
                            }
                    }
                    HStack(alignment: .top, spacing: 18) {
                        Labeled(label: "Model") {
                            VStack(alignment: .leading, spacing: 6) {
                                if aiModels.isEmpty {
                                    TextField(aiProvider == "openrouter" ? "openai/gpt-4o-mini" : "gpt-4o-mini", text: $aiModel).fieldBox()
                                } else {
                                    Picker("", selection: $aiModel) {
                                        ForEach(aiModels.contains(aiModel) ? aiModels : [aiModel] + aiModels, id: \.self) { Text($0).tag($0) }
                                    }.labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                HStack(spacing: 8) {
                                    Button(aiLoading ? "Loading…" : (aiModels.isEmpty ? "Load model list" : "Refresh list")) { loadModels() }
                                        .buttonStyle(SoftButton()).disabled(aiLoading)
                                    if let n = aiModelsNote { Text(n).font(.system(size: 11.5)).foregroundColor(Theme.amber).lineLimit(2) }
                                }
                            }
                        }
                        Labeled(label: "Your API key") { SecureField(s.hasAIKey ? "Saved in your Keychain" : "", text: $aiKey).textFieldStyle(.plain).fieldBox() }
                    }.padding(.top, 16)
                    HStack(spacing: 10) {
                        Text("Your own key, so the cost is on your account. The key stays in your Keychain. When you generate notes, that call's transcript is sent to \(aiProvider == "openrouter" ? "OpenRouter" : "OpenAI"). Nothing else is.")
                            .font(.system(size: 11.5)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
                        if s.hasAIKey { Button("Remove key") { Keychain.setAIKey(""); s.hasAIKey = false; aiKey = "" }.buttonStyle(SoftButton()) }
                    }.padding(.top, 10)
                    ToggleRow(title: "Write notes after every call", detail: "Off by default. When on, every call's transcript is sent to \(aiProvider == "openrouter" ? "OpenRouter" : "OpenAI") as soon as it's written. When off, you press Generate notes on the calls you choose.", isOn: $aiAuto).padding(.top, 8)

                    Rectangle().fill(Theme.line2).frame(height: 1).padding(.vertical, 14)

                    // ---------- Advanced (collapsed)
                    AdvancedSection(model: $model, transcribe: transcribe, video: $videoQuality, languages: $languages, indic: $indicModel, hindiScript: $hindiScript)
                }.padding(.horizontal, 30).padding(.top, 22).padding(.bottom, 18)
            }

            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(spacing: 10) {
                Button(testing ? "Testing…" : "Test connection") { runTest() }.buttonStyle(SoftButton()).disabled(testing || bucket.isEmpty || access.isEmpty)
                Spacer()
                Button("Cancel", action: close).buttonStyle(GhostButton()).keyboardShortcut(.cancelAction)
                Button("Save") { s.save(config: draft(), secret: secret, aiKey: aiKey.trimmingCharacters(in: .whitespacesAndNewlines)); close() }.buttonStyle(SolidButton())
                    .keyboardShortcut(.defaultAction).disabled(!canSave)
            }.padding(.horizontal, 30).padding(.vertical, 16)
        }
        .frame(width: 560, height: 700)
        .background(Theme.linen).foregroundColor(Theme.ink).tint(Theme.green)
        .onAppear(perform: load)
    }

    /// Fills the model dropdown from the provider's own list. Uses the key typed above, else the saved one. Falls back to typing a model name.
    private func loadModels() {
        let provider = aiProvider
        let typed = aiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = typed.isEmpty ? (Keychain.aiKey() ?? "") : typed
        aiModels = []; aiModelsNote = nil
        if provider == "openai" && key.isEmpty { aiModelsNote = "Add your key to load OpenAI's models, or type a model name."; return }
        aiLoading = true
        Task {
            do {
                let list = try await NotesAI.models(provider: provider, key: key)
                guard provider == aiProvider else { return }   // user switched provider meanwhile
                aiModels = list; aiModelsNote = list.isEmpty ? "The list came back empty. Type a model name." : nil
            } catch { if provider == aiProvider { aiModelsNote = error.localizedDescription } }
            aiLoading = false
        }
    }

    private func load() {
        let c = s.config
        defer { loadModels() }
        endpoint = c.endpoint; region = c.region; bucket = c.bucket; prefix = c.prefix; access = c.accessKey
        ask = c.askConsent; transcribe = c.transcribe; offerCalls = c.offerCalls; model = c.model; autoUpload = c.autoUpload; videoQuality = c.videoQuality; languages = c.languages; indicModel = c.indicModel; hindiScript = c.hindiScript
        hkKey = c.hotkeyKey; hkMods = c.hotkeyMods; hkLabel = c.hotkeyLabel
        aiProvider = c.aiProvider; aiModel = c.aiModel; aiAuto = c.aiAuto
        provider = c.endpoint.contains("googleapis") ? .gcs : (c.endpoint == "s3.amazonaws.com" ? .s3 : .other)
    }

    private func draft() -> Config {
        var c = Config()
        c.endpoint = endpoint.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "https://", with: "")
        c.region = region.trimmingCharacters(in: .whitespaces)
        c.bucket = bucket.trimmingCharacters(in: .whitespaces)
        c.prefix = prefix.trimmingCharacters(in: .whitespaces)
        c.accessKey = access.trimmingCharacters(in: .whitespaces)
        c.askConsent = ask; c.transcribe = transcribe; c.offerCalls = offerCalls; c.model = model; c.autoUpload = autoUpload; c.videoQuality = videoQuality; c.languages = languages; c.indicModel = indicModel; c.hindiScript = hindiScript
        c.hotkeyKey = hkKey; c.hotkeyMods = hkMods; c.hotkeyLabel = hkLabel
        c.aiProvider = aiProvider; c.aiModel = aiModel.trimmingCharacters(in: .whitespaces).isEmpty ? Config().aiModel : aiModel.trimmingCharacters(in: .whitespaces); c.aiAuto = aiAuto
        return c
    }

    private func runTest() {
        testing = true; result = nil
        let c = draft(), sec = secret
        Task {
            let err = await s.test(c, secret: sec)
            testing = false
            result = err == nil ? (true, "It works. We left a tiny test file in \(c.bucket).")
                                : (false, "Couldn't connect. \(String(err!.prefix(140))) Check the key and try again.")
        }
    }
}

struct ToggleRow: View {
    let title: String, detail: String
    @Binding var isOn: Bool
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).tint(Theme.green)
        }.padding(.vertical, 13)
    }
}

// MARK: name the speakers

struct SpeakersSheet: View {
    let rec: Recording
    @ObservedObject var s = AppState.shared
    @State private var names: [String: String] = [:]
    @State private var tf: TFile?
    @State private var confirmMerge = false

    /// Speakers the rep gave the same name (ignoring case), e.g. ["Speaker 1", "Speaker 2"] both "Dan".
    private var sameName: [[String]] {
        guard let tf else { return [] }
        func key(_ w: String) -> String { (names[w] ?? "").trimmingCharacters(in: .whitespaces).lowercased() }
        let sp = Transcript.speakers(tf); var seen = Set<String>(); var out: [[String]] = []
        for w in sp where !key(w).isEmpty && seen.insert(key(w)).inserted {
            let g = sp.filter { key($0) == key(w) }
            if g.count > 1 { out.append(g) }
        }
        return out
    }
    private var mergeText: String {
        sameName.map { g in g.joined(separator: " and ") + " are both named \(names[g[0]]?.trimmingCharacters(in: .whitespaces) ?? "")." }.joined(separator: " ")
            + " Their lines will combine into one speaker. This can't be undone."
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Tile(symbol: "person.2.fill", tint: Theme.green, bg: Theme.tint, size: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Who said what?").font(.system(size: 21, weight: .semibold)).tracking(-0.5)
                    Text("Names show in the transcript and on the replay page.").font(.system(size: 12)).foregroundColor(Theme.soft)
                }
                Spacer()
            }.padding(.horizontal, 28).padding(.top, 26)

            ScrollView {
                VStack(spacing: 12) {
                    if let tf {
                        let order = Transcript.speakers(tf).filter { $0 != "You" }
                        ForEach(Transcript.speakers(tf), id: \.self) { who in
                            HStack(alignment: .top, spacing: 14) {
                                Avatar(label: names[who].flatMap { $0.isEmpty ? nil : $0 } ?? who, style: Avatar.style(who, order))
                                VStack(alignment: .leading, spacing: 8) {
                                    Labeled(label: who) { TextField("Add a name", text: Binding(get: { names[who] ?? "" }, set: { names[who] = $0 })).fieldBox() }
                                    if let t = Transcript.turns(tf).first(where: { $0.who == who }) {
                                        Text("\"\(String(t.text.prefix(80)))\(t.text.count > 80 ? "…" : "")\"  \(Transcript.stamp(t.start))")
                                            .font(.system(size: 11.5)).foregroundColor(Theme.soft).lineLimit(2)
                                    }
                                }
                            }.padding(.horizontal, 16).padding(.vertical, 14).card()
                        }
                    } else { Text("No transcript found.").font(.system(size: 13)).foregroundColor(Theme.soft) }
                }.padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 8)
            }

            HStack(spacing: 14) {
                Text("Pip finds speakers on its own. Short interjections like \"yeah\" can fool it.")
                    .font(.system(size: 11.5)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 250, alignment: .leading)
                Spacer()
                Button("Cancel") { s.renaming = nil }.buttonStyle(GhostButton()).keyboardShortcut(.cancelAction)
                Button("Save names") {
                    if sameName.isEmpty { s.saveNames(rec, names); s.renaming = nil } else { confirmMerge = true }
                }.buttonStyle(SolidButton()).keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 28).padding(.vertical, 16)
        }
        .alert("Merge these speakers?", isPresented: $confirmMerge) {
            Button("Merge") { s.saveNames(rec, names, merge: sameName); s.renaming = nil }
            Button("Cancel", role: .cancel) {}
        } message: { Text(mergeText) }
        .frame(width: 520, height: 560)
        .background(Theme.linen).foregroundColor(Theme.ink).tint(Theme.green)
        .onAppear { tf = s.loadTranscript(rec); names = tf?.names ?? [:] }
    }
}
