import SwiftUI
import AppKit

/// Clean-up actions for the Advanced section. Everything here is local: nothing in your bucket is touched.
extension AppState {
    func size(of url: URL) -> Int64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        return e.compactMap { ($0 as? URL).flatMap { try? $0.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize } }.reduce(0) { $0 + Int64($1) }
    }

    var localStats: (all: Int, allBytes: Int64, up: Int, upBytes: Int64) {
        let fm = FileManager.default
        func bytes(_ r: Recording) -> Int64 { ((try? fm.attributesOfItem(atPath: dir.appendingPathComponent(r.file).path))?[.size] as? Int64) ?? 0 }
        let all = recordings, up = recordings.filter { $0.state == .uploaded }
        return (all.count, all.map(bytes).reduce(0, +), up.count, up.map(bytes).reduce(0, +))
    }

    /// Deletes recordings (video, transcript, leftover tracks) from this Mac. `onlyUploaded` keeps anything not yet safely in the bucket.
    @discardableResult func deleteLocal(onlyUploaded: Bool) -> Int {
        let fm = FileManager.default
        let doomed = recordings.filter { !onlyUploaded || $0.state == .uploaded }
        for r in doomed {
            try? fm.removeItem(at: dir.appendingPathComponent(r.file))
            try? fm.removeItem(at: transcriptURL(r))
            try? fm.removeItem(at: workDir.appendingPathComponent(stem(r) + ".mic.m4a"))
            try? fm.removeItem(at: workDir.appendingPathComponent(stem(r) + ".sys.m4a"))
            transcriptCache[stem(r)] = nil
        }
        let ids = Set(doomed.map(\.id))
        recordings.removeAll { ids.contains($0.id) }
        if let sel = selectedID, ids.contains(sel) { selectedID = recordings.first?.id }
        saveHistory()
        logLine("deleted \(doomed.count) local recording(s) (onlyUploaded=\(onlyUploaded))")
        return doomed.count
    }

    /// Removes every downloaded speech model (they download again when needed). Returns the bytes freed.
    @discardableResult func deleteSpeechModels() -> Int64 {
        let fm = FileManager.default
        let fluid = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FluidAudio/Models")
        let folders = [SpeechModels.dir] + ((try? fm.contentsOfDirectory(at: fluid, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.contains("parakeet") }
        let freed = folders.map(size(of:)).reduce(0, +)
        folders.forEach { try? fm.removeItem(at: $0) }
        modelTick += 1
        logLine("deleted speech models, freed \(freed) bytes")
        return freed
    }

    func forgetSecret() { Keychain.setSecret(""); hasSecret = false; logLine("secret key removed from Keychain") }

    /// Back to defaults (bucket, preferences, shortcut). Recordings and the saved secret stay.
    func resetSettings() {
        let c = Config(); c.save(); config = c
        DistributedNotificationCenter.default().postNotificationName(Notification.Name("ai.skima.replay.config"), object: nil, userInfo: nil, deliverImmediately: true)
        logLine("settings reset to defaults")
    }
}

func fmtBytes(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

/// One row in Advanced: what it does, what it will cost you, and a button that asks first.
struct CleanupRow: View {
    let title: String, detail: String, button: String
    var enabled = true
    let confirmTitle: String, confirmDetail: String
    let action: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 11.5)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(button) {
                let a = NSAlert(); a.alertStyle = .critical
                a.messageText = confirmTitle; a.informativeText = confirmDetail
                a.addButton(withTitle: button); a.addButton(withTitle: "Keep it")
                if a.runModal() == .alertFirstButtonReturn { action() }
            }.buttonStyle(SoftButton()).disabled(!enabled)
        }.padding(.vertical, 11)
    }
}

/// Power-user corner, collapsed by default: the speech model and the clean-up actions.
struct AdvancedSection: View {
    @Binding var model: String
    var transcribe: Bool
    @Binding var video: String
    @Binding var languages: [String]
    @Binding var indic: String
    @Binding var hindiScript: String
    @ObservedObject var s = AppState.shared
    @State private var open = ProcessInfo.processInfo.environment["PIP_ADV_OPEN"] != nil   // env only for screenshots
    @State private var note: String?

    var body: some View {
        _ = s.modelTick
        let st = s.localStats
        return VStack(alignment: .leading, spacing: 0) {
            Button(action: { withAnimation(.easeOut(duration: 0.18)) { open.toggle() } }) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
                    Text("Advanced").font(.system(size: 15, weight: .semibold))
                    Text("For power users").font(.system(size: 12)).foregroundColor(Theme.soft)
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)

            if open {
                VStack(alignment: .leading, spacing: 0) {
                    if transcribe {
                        ModelSection(model: $model, languages: languages, indic: indic)
                        if model == "auto" { Rectangle().fill(Theme.line2).frame(height: 1); LanguagesSection(languages: $languages, indic: $indic, hindiScript: $hindiScript) }
                    } else {
                        Text("Turn on transcription in Preferences to choose a speech model.").font(.system(size: 11.5)).foregroundColor(Theme.soft).padding(.vertical, 13)
                    }
                    Rectangle().fill(Theme.line2).frame(height: 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Video quality").font(.system(size: 13, weight: .semibold))
                        Segmented(options: [("sharp", "Best"), ("light", "Light")], selection: $video).frame(maxWidth: 220)
                        Text(video == "light" ? "1280 pixels wide. Smallest files, easiest on older Macs."
                                              : "Your screen's full resolution (up to 4K), so text stays crisp. Files can be several times larger on busy screens.")
                            .font(.system(size: 11.5)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
                    }.padding(.vertical, 13)
                    Rectangle().fill(Theme.line2).frame(height: 1)
                    Text("Clean up").font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.soft).padding(.top, 14)
                    Text("These only touch this Mac. Calls already in your bucket stay there.").font(.system(size: 11.5)).foregroundColor(Theme.soft).padding(.top, 2)

                    CleanupRow(title: "Free up space", detail: "Delete local copies of calls that are already in your bucket (\(st.up) call\(st.up == 1 ? "" : "s"), \(fmtBytes(st.upBytes))).",
                               button: "Delete copies", enabled: st.up > 0,
                               confirmTitle: "Delete \(st.up) local call\(st.up == 1 ? "" : "s")?",
                               confirmDetail: "They stay in your bucket. Only the copies on this Mac go, including transcripts. Calls not uploaded yet are kept.") {
                        let n = s.deleteLocal(onlyUploaded: true); note = "Deleted \(n) local call\(n == 1 ? "" : "s")."
                    }
                    CleanupRow(title: "Delete every recording here", detail: "All \(st.all) call\(st.all == 1 ? "" : "s") on this Mac, \(fmtBytes(st.allBytes)), uploaded or not.",
                               button: "Delete all", enabled: st.all > 0,
                               confirmTitle: "Delete all \(st.all) recording\(st.all == 1 ? "" : "s") from this Mac?",
                               confirmDetail: "Calls that have not uploaded yet will be gone for good. This can't be undone.") {
                        let n = s.deleteLocal(onlyUploaded: false); note = "Deleted \(n) recording\(n == 1 ? "" : "s")."
                    }
                    CleanupRow(title: "Remove downloaded speech models", detail: "Frees the space they use. Pip downloads one again the next time it needs it.",
                               button: "Remove models",
                               confirmTitle: "Remove all downloaded speech models?",
                               confirmDetail: "The next transcript will download its model again.") {
                        let b = s.deleteSpeechModels(); note = "Freed \(fmtBytes(b))."
                    }
                    CleanupRow(title: "Forget the saved secret key", detail: "Removes it from your Keychain. Uploads pause until you enter it again.",
                               button: "Forget key", enabled: s.hasSecret,
                               confirmTitle: "Remove the secret key from your Keychain?",
                               confirmDetail: "Pip can't upload until you enter it again in Upload settings.") {
                        s.forgetSecret(); note = "Secret key removed."
                    }
                    CleanupRow(title: "Reset settings", detail: "Back to defaults: bucket, preferences and shortcut. Recordings and the secret key stay.",
                               button: "Reset",
                               confirmTitle: "Reset all settings to defaults?",
                               confirmDetail: "Your bucket details, preferences, speech model and shortcut go back to how Pip started. Close and reopen Settings to see them.") {
                        s.resetSettings(); note = "Settings reset."
                    }
                    if let note { Text(note).font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.greenDeep).padding(.top, 6) }
                }.padding(.top, 8)
            }
        }
    }
}
