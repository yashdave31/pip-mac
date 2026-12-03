import SwiftUI

// The Pip window: a library of calls on the left, the selected call (or the live recording) on the right.

struct MainView: View {
    @ObservedObject var s = AppState.shared

    var body: some View {
        ZStack {
            if s.showSetup { SetupView() } else { LibraryView() }
        }
        .frame(minWidth: 860, minHeight: 560)
        .background(Theme.linen)
        .foregroundColor(Theme.ink)
        .tint(Theme.green)
        .overlay(alignment: .bottom) {
            if let t = s.toast {
                Text(t).font(.system(size: 12, weight: .medium)).foregroundColor(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(Capsule().fill(Theme.ink.opacity(0.92)))
                    .padding(.bottom, 18).transition(.opacity)
            }
        }
        .animation(Motion.fade, value: s.toast)
        .onAppear { s.refreshPermissions() }
    }
}

struct LibraryView: View {
    @ObservedObject var s = AppState.shared
    @State private var showSettings = false

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(showSettings: $showSettings).frame(width: 300)
            Rectangle().fill(Theme.line).frame(width: 1)
            DetailPane(showSettings: $showSettings)
        }
        .sheet(isPresented: $showSettings) { SettingsView(close: { showSettings = false }) }
        .sheet(item: $s.renaming) { rec in SpeakersSheet(rec: rec) }
    }
}

// MARK: sidebar

struct Sidebar: View {
    @ObservedObject var s = AppState.shared
    @Binding var showSettings: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BirdMark(size: 30)
                Text("Pip").font(.system(size: 17, weight: .semibold)).tracking(-0.35)
                Spacer()
                Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(IconButton()).help("Settings").accessibilityLabel("Settings")
            }
            .frame(height: 34).padding(.horizontal, 18).padding(.top, 46)

            RecordPanel().padding(.horizontal, 14).padding(.top, 14)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundColor(Theme.soft)
                TextField("Find something someone said", text: $s.query).textFieldStyle(.plain).font(.system(size: 13))
                if !s.query.isEmpty {
                    Button { s.query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(Theme.soft) }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 11).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .padding(.horizontal, 14).padding(.top, 12)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if s.phase == .recording { GroupTitle("Now"); LiveRow() }
                    let groups = s.groups()
                    ForEach(groups) { g in
                        GroupTitle(g.title)
                        ForEach(g.items) { r in CallRow(rec: r) }
                    }
                    if groups.isEmpty && s.phase != .recording {
                        Text(s.recordings.isEmpty ? Copy.noCalls : Copy.noMatch)
                            .font(.system(size: 12)).foregroundColor(Theme.soft).multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity).padding(.top, 36).padding(.horizontal, 24)
                    }
                }.padding(.horizontal, 10).padding(.bottom, 10)
            }

            Rectangle().fill(Theme.line).frame(height: 1)
            SidebarFooter(showSettings: $showSettings)
        }
        .frame(maxHeight: .infinity)
        .background(Theme.oat)
    }
}

struct GroupTitle: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.soft).padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 5) }
}

struct SidebarFooter: View {
    @ObservedObject var s = AppState.shared
    @Binding var showSettings: Bool
    var body: some View {
        HStack(spacing: 8) {
            if s.uploadReady {
                Image(systemName: "checkmark.icloud").font(.system(size: 13)).foregroundColor(Theme.green)
                Text(s.isUploading ? "Uploading to \(s.config.bucket)…" : "Saving to \(s.config.bucket)").font(.system(size: 12)).foregroundColor(Theme.soft).lineLimit(1)
                Spacer()
            } else {
                Image(systemName: "icloud.slash").font(.system(size: 13)).foregroundColor(Theme.amber)
                Text("Calls stay on this Mac").font(.system(size: 12)).foregroundColor(Theme.soft)
                Spacer()
                Button("Set up") { showSettings = true }.buttonStyle(SoftButton())
            }
        }.padding(.horizontal, 18).frame(height: 46)
    }
}

struct RecordPanel: View {
    @ObservedObject var s = AppState.shared
    var body: some View {
        let rec = s.phase == .recording
        let busy = s.phase == .starting || s.phase == .saving
        HStack(spacing: 14) {
            Button { Task { await s.toggle() } } label: { RecordGlyph(recording: rec) }
                .buttonStyle(PressScale()).disabled(busy)
                .help(rec ? "Stop recording" : "Start recording")
                .accessibilityLabel(rec ? "Stop recording" : "Start recording")
            VStack(alignment: .leading, spacing: 2) {
                if rec {
                    Text(clock(s.elapsed)).font(.system(size: 28, weight: .semibold, design: .rounded)).tracking(-1).monospacedDigit().foregroundColor(Theme.rec)
                    HStack(spacing: 5) { Text("Press"); KeyCap(text: s.config.hotkeyLabel); Text("to stop") }.font(.system(size: 12)).foregroundColor(Theme.soft).padding(.top, 2)
                } else {
                    Text(busy ? "Saving…" : "Record a call").font(.system(size: 14, weight: .semibold)).tracking(-0.2)
                    Text("Screen, call audio and mic").font(.system(size: 12)).foregroundColor(Theme.soft)
                    HStack(spacing: 6) { KeyCap(text: s.config.hotkeyLabel); Text("from anywhere").font(.system(size: 12)).foregroundColor(Theme.soft) }.padding(.top, 6)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(rec ? Color(hex: 0xE9C5C0) : Theme.line, lineWidth: 1))
        .shadow(color: (rec ? Theme.rec : Color(hex: 0x4A3F28)).opacity(0.08), radius: 10, y: 4)
    }
}

struct RecordGlyph: View {
    let recording: Bool
    var size: CGFloat = 52
    @Environment(\.accessibilityReduceMotion) var rm
    var body: some View {
        let tint = recording ? Theme.rec : Theme.green
        ZStack {
            Circle().stroke(tint.opacity(0.16), lineWidth: 5).frame(width: size + 10, height: size + 10)
            Circle()
                .fill(LinearGradient(colors: recording ? [Color(hex: 0xDC5A4F), Theme.rec] : [Color(hex: 0x45A56E), Theme.greenDeep], startPoint: .top, endPoint: .bottom))
                .frame(width: size, height: size).shadow(color: tint.opacity(0.32), radius: 7, y: 4)
            RoundedRectangle(cornerRadius: recording ? 4 : 8, style: .continuous).fill(Color.white).frame(width: 16, height: 16)
                .shadow(color: Color.black.opacity(0.2), radius: 1, y: 1)
        }
        .frame(width: size + 10, height: size + 10)
        .animation(Motion.move(rm), value: recording)
    }
}

// MARK: call rows

struct LiveRow: View {
    @ObservedObject var s = AppState.shared
    var body: some View {
        HStack(spacing: 11) {
            Tile(symbol: "waveform", tint: Theme.rec, bg: Theme.recTint)
            VStack(alignment: .leading, spacing: 1) {
                Text(startText).font(.system(size: 13, weight: .semibold))
                Text("Recording").font(.system(size: 12)).foregroundColor(Theme.rec)
            }
            Spacer()
        }
        .padding(.horizontal, 10).frame(height: 54)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }
    private var startText: String {
        let f = DateFormatter(); f.dateFormat = "h:mm a"; return f.string(from: s.startedAt ?? Date())
    }
}

struct CallRow: View {
    let rec: Recording
    @ObservedObject var s = AppState.shared
    @State private var hover = false

    var body: some View {
        let selected = s.selected?.id == rec.id
        Button { s.selectedID = rec.id } label: {
            HStack(spacing: 11) {
                Tile(symbol: tile.symbol, tint: tile.fg, bg: tile.bg)
                VStack(alignment: .leading, spacing: 1) {
                    Text(rec.title ?? s.timeTitle(rec)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(subtitle).font(.system(size: 12)).foregroundColor(warn ? Theme.amber : Theme.soft).lineLimit(1)
                    if let p = s.progress[rec.id] { Bar(value: p).padding(.top, 3) }
                    else if s.transcribing == rec.id { Bar(value: s.transcribeProgress).padding(.top, 3) }
                }
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, 10).frame(height: 54)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(selected ? Theme.card : (hover ? Color.black.opacity(0.03) : .clear)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? Theme.line : .clear, lineWidth: 1))
            .shadow(color: Color.black.opacity(selected ? 0.06 : 0), radius: 2, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .accessibilityLabel("Call at \(s.timeTitle(rec))")
    }

    private var warn: Bool { rec.state == .failed || rec.transcript == .failed }
    private var tile: (symbol: String, fg: Color, bg: Color) {
        if warn { return ("exclamationmark.triangle.fill", Theme.amber, Theme.amberTint) }
        if rec.state == .uploaded { return ("waveform", Theme.greenDeep, Theme.tint) }
        return ("waveform", Theme.soft, Color.black.opacity(0.07))
    }
    private var subtitle: String {
        if rec.transcript == .failed { return "Transcript failed. Click to retry." }
        if rec.state == .failed { return "Upload failed. Pip will retry." }
        var parts: [String] = []
        if rec.title != nil { parts.append(s.timeTitle(rec)) }
        if let d = s.humanDuration(rec.duration) { parts.append(d) }
        if let n = rec.speakers { parts.append(n == 1 ? "1 speaker" : "\(n) speakers") }
        if s.progress[rec.id] != nil { parts.append("uploading") }
        else if s.transcribing == rec.id { parts.append("writing it down") }
        else if rec.state == .pending { parts.append(s.uploadReady ? "waiting" : "on this Mac") }
        return parts.joined(separator: ", ")
    }
    @ViewBuilder private var trailing: some View {
        if let p = s.progress[rec.id] { ProgressRing(progress: p) }
        else if rec.state == .uploaded { Image(systemName: "checkmark.icloud").font(.system(size: 13)).foregroundColor(Theme.green) }
    }
}

/// Thin determinate bar; a sliding sliver when there is no figure yet (value nil).
struct Bar: View {
    let value: Double?
    @State private var slide = false
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                if let v = value { Capsule().fill(Theme.green).frame(width: max(6, g.size.width * v)).animation(.easeOut(duration: 0.3), value: v) }
                else { Capsule().fill(Theme.green).frame(width: g.size.width * 0.3).offset(x: slide ? g.size.width * 0.7 : 0).onAppear { withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { slide = true } } }
            }
        }.frame(height: 4).clipShape(Capsule())
    }
}

struct BarProgress: View {
    let value: Double?
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack { Text(label).font(.system(size: 12, weight: .semibold)); Spacer(); if let v = value { Text("\(Int(v * 100))%").font(.system(size: 12)).foregroundColor(Theme.soft).monospacedDigit() } }
            Bar(value: value)
        }
    }
}

struct ProgressRing: View {
    let progress: Double
    var body: some View {
        ZStack {
            Circle().stroke(Theme.line, lineWidth: 2.4)
            Circle().trim(from: 0, to: max(0.08, progress)).stroke(Theme.green, style: StrokeStyle(lineWidth: 2.4, lineCap: .round)).rotationEffect(.degrees(-90))
        }.frame(width: 16, height: 16)
    }
}

// MARK: detail

struct DetailPane: View {
    @ObservedObject var s = AppState.shared
    @Binding var showSettings: Bool
    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if s.phase != .idle { RecordingPane() }
                else if let rec = s.selected { CallDetail(rec: rec) }
                else { EmptyPane() }
            }
            if !(s.screenOK && s.micOK) && s.phase == .idle { PermissionBanner() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.linen)
    }
}

struct PermissionBanner: View {
    @ObservedObject var s = AppState.shared
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill").foregroundColor(Theme.amber)
            Text(!s.screenOK ? "Pip needs screen recording to see the call." : "Pip needs the microphone to hear you.").font(.system(size: 12.5, weight: .medium))
            Spacer()
            Button("Allow") { if !s.screenOK { s.requestScreen() } else { s.requestMic() } }.buttonStyle(SolidButton())
        }
        .padding(.horizontal, 14).frame(height: 44)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.amberTint))
        .padding(.horizontal, 24).padding(.top, 44)
    }
}

struct EmptyPane: View {
    @ObservedObject var s = AppState.shared
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Bird().frame(width: 170, height: 170).shadow(color: Theme.greenDeep.opacity(0.22), radius: 14, y: 12)
                HStack(spacing: 5) { ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.soft).frame(width: 6, height: 6) } }
                    .frame(width: 58, height: 36).background(Capsule().fill(Theme.card))
                    .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1)).shadow(color: Color.black.opacity(0.08), radius: 6, y: 3)
                    .offset(x: 34, y: 0)
            }.frame(width: 220, height: 180)
            Text(Copy.empty.0).font(.system(size: 28, weight: .semibold)).tracking(-0.8).padding(.top, 22)
            Text(Copy.empty.1).font(.system(size: 15)).foregroundColor(Theme.soft).padding(.top, 10)
            HStack(spacing: 8) { Text("Or press").font(.system(size: 12)).foregroundColor(Theme.soft); KeyCap(text: s.config.hotkeyLabel) }.padding(.top, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RadialGradient(colors: [Theme.tint2.opacity(0.75), .clear], center: .init(x: 0.5, y: 0.42), startRadius: 0, endRadius: 300))
    }
}

// MARK: a call

struct CallDetail: View {
    let rec: Recording
    @ObservedObject var s = AppState.shared
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 34).padding(.top, 46)
            Group {
                if let tf = s.loadTranscript(rec) {
                    VStack(spacing: 14) {
                        NotesCard(rec: rec).padding(.horizontal, 34)
                        TranscriptView(tf: tf, query: s.query)
                    }
                } else {
                    TranscriptState(rec: rec)
                }
            }.padding(.top, 18)
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 0) {
                if editing {
                    TextField("Meeting name", text: $draft, onCommit: { s.setTitle(rec, draft); editing = false })
                        .textFieldStyle(.plain).font(.system(size: 26, weight: .semibold)).tracking(-0.6)
                        .onExitCommand { editing = false }
                } else {
                    Text(rec.title ?? s.dayTitle(rec)).font(.system(size: 26, weight: .semibold)).tracking(-0.6).lineLimit(2)
                        .onTapGesture(count: 2) { draft = rec.title ?? ""; editing = true }
                }
                Text(meta).font(.system(size: 13)).foregroundColor(Theme.soft).padding(.top, 6)
                HStack(spacing: 8) { chips }.padding(.top, 12)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) { actions }.fixedSize(horizontal: true, vertical: false).padding(.top, 2)
        }
    }

    private var meta: String {
        var p: [String] = []
        if rec.title != nil { p.append(s.dayTitle(rec)) }
        if let d = s.humanDuration(rec.duration) { p.append(d) }
        if let n = rec.speakers { p.append(n == 1 ? "1 speaker" : "\(n) speakers") }
        if rec.bytes > 0 { p.append(ByteCountFormatter.string(fromByteCount: rec.bytes, countStyle: .file)) }
        return p.joined(separator: ", ")
    }

    @ViewBuilder private var chips: some View {
        if s.progress[rec.id] != nil { Chip(text: "Uploading", tint: Theme.green, bg: Theme.tint, icon: "arrow.up") }
        else if rec.state == .uploaded { Chip(text: "Uploaded", tint: Theme.greenDeep, bg: Theme.tint, icon: "checkmark.icloud") }
        else if rec.state == .failed { Chip(text: "Upload failed", tint: Theme.amber, bg: Theme.amberTint, icon: "exclamationmark.triangle") }
        else { Chip(text: s.uploadReady ? "Waiting to upload" : "On this Mac", tint: Theme.soft, bg: Color.black.opacity(0.07)) }
        switch rec.transcript {
        case .done: Chip(text: "Transcript ready", tint: Theme.greenDeep, bg: Theme.tint, icon: "text.alignleft")
        case .pending: Chip(text: s.transcribing == rec.id ? "Writing it down" : "Transcript queued", tint: Theme.soft, bg: Color.black.opacity(0.07), icon: "text.alignleft")
        case .failed: Chip(text: "Transcript failed", tint: Theme.amber, bg: Theme.amberTint, icon: "exclamationmark.triangle")
        case nil: EmptyView()
        }
    }

    @ViewBuilder private var actions: some View {
        if !s.config.autoUpload && rec.state != .uploaded && s.uploadReady && s.progress[rec.id] == nil && s.transcribing != rec.id && rec.transcript != .pending {
            Button("Upload now") { s.uploadNow(rec) }.buttonStyle(SolidButton(large: true)).help("Send this call to your bucket")
        }
        Button { draft = rec.title ?? ""; editing = true } label: { Image(systemName: "pencil") }.buttonStyle(IconButton()).help("Name this call").accessibilityLabel("Name this call")
        if rec.state == .uploaded && rec.key != nil {
            Button { s.copyReplayLink(rec) } label: { HStack(spacing: 7) { Image(systemName: "link").font(.system(size: 13, weight: .semibold)); Text("Copy replay link") } }
                .buttonStyle(SolidButton(large: true)).help("A private link that works for 7 days")
        }
        if rec.state == .failed || rec.transcript == .failed {
            Button("Retry") { s.retry(rec) }.buttonStyle(SoftButton())
        }
        if s.hasTranscript(rec) {
            Button { s.renaming = rec } label: { Image(systemName: "person.2") }.buttonStyle(IconButton()).help("Name the speakers").accessibilityLabel("Name the speakers")
            Button { s.openTranscript(rec) } label: { Image(systemName: "text.alignleft") }.buttonStyle(IconButton()).help("Open the transcript as text").accessibilityLabel("Open transcript")
        }
        if let uri = rec.uri {
            Button { s.copy(uri) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(IconButton()).help("Copy the bucket path\n\(uri)").accessibilityLabel("Copy bucket path")
        }
        if s.localExists(rec) {
            Button { s.reveal(rec) } label: { Image(systemName: "folder") }.buttonStyle(IconButton()).help("Show in Finder").accessibilityLabel("Show in Finder")
        }
    }
}

struct TranscriptState: View {
    let rec: Recording
    @ObservedObject var s = AppState.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let p = s.progress[rec.id] { BarProgress(value: p, label: "Uploading to \(s.config.bucket)").frame(maxWidth: 520).padding(.bottom, 6) }
            switch rec.transcript {
            case .pending:
                Text(s.transcribing == rec.id ? Copy.writing + "…" : "Waiting for its turn to be written down.").font(.system(size: 15)).foregroundColor(Theme.soft)
                if s.transcribing == rec.id { BarProgress(value: s.transcribeProgress, label: "Writing it down").frame(maxWidth: 520) }
                VStack(alignment: .leading, spacing: 10) {
                    ForEach([0.92, 0.7, 0.84, 0.5], id: \.self) { w in
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.black.opacity(0.06)).frame(height: 12).frame(maxWidth: 520 * w, alignment: .leading)
                    }
                }.padding(.top, 8)
            case .failed:
                Text("Couldn't write this one down.").font(.system(size: 15, weight: .semibold))
                Text(rec.tError ?? "Something went wrong.").font(.system(size: 12)).foregroundColor(Theme.soft).lineLimit(3)
                Button("Try again") { s.retry(rec) }.buttonStyle(SoftButton()).padding(.top, 4)
            case .done:
                Text("The transcript file is missing from this Mac.").font(.system(size: 15)).foregroundColor(Theme.soft)
            case nil:
                Text("Transcription was off for this call.").font(.system(size: 15)).foregroundColor(Theme.soft)
                Text("Turn it on in settings and it works from the next call.").font(.system(size: 12)).foregroundColor(Theme.soft)
            }
            Spacer()
        }.padding(.horizontal, 34).padding(.top, 6).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// AI notes for a call: Generate / Regenerate, and the notes once they exist.
struct NotesCard: View {
    let rec: Recording
    @ObservedObject var s = AppState.shared
    @State private var open = true

    var body: some View {
        let _ = s.notesVersion
        let notes = s.loadNotes(rec)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("Notes").font(.system(size: 13, weight: .semibold))
                Spacer()
                if s.notesBusy.contains(rec.id) {
                    ProgressView().controlSize(.small)
                    Text("Writing notes…").font(.system(size: 12)).foregroundColor(Theme.soft)
                } else if s.hasAIKey {
                    Button(notes == nil ? "Generate notes" : "Regenerate") { s.generateNotes(rec) }.buttonStyle(SoftButton())
                } else {
                    Text("Add an OpenAI or OpenRouter key in Settings to write notes.").font(.system(size: 12)).foregroundColor(Theme.soft)
                }
                if notes != nil {
                    Button { open.toggle() } label: { Image(systemName: open ? "chevron.up" : "chevron.down") }.buttonStyle(IconButton())
                        .accessibilityLabel(open ? "Hide notes" : "Show notes")
                }
            }
            if let e = s.notesError[rec.id] { Text(e).font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.amber).fixedSize(horizontal: false, vertical: true) }
            if open, let n = notes {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !n.summary.isEmpty { Text(n.summary).font(.system(size: 14)).lineSpacing(3) }
                        section("Discussed", n.discussed)
                        section("Decisions", n.decisions)
                        if !n.actions.isEmpty {
                            Text("Action items").font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.soft)
                            ForEach(Array(Set(n.actions.map(\.who))).sorted(), id: \.self) { who in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(who).font(.system(size: 13, weight: .semibold))
                                    ForEach(Array(n.actions.filter { $0.who == who }.enumerated()), id: \.offset) { _, a in
                                        Text("• " + a.item).font(.system(size: 13.5))
                                    }
                                }
                            }
                        }
                        Text("Written by AI (\(n.model)). Check it against the transcript. Rename speakers, then Regenerate, to use real names.")
                            .font(.system(size: 11)).foregroundColor(Theme.soft)
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }.frame(maxHeight: 260)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity, alignment: .leading).card()
    }

    @ViewBuilder private func section(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.soft)
                ForEach(Array(items.enumerated()), id: \.offset) { _, t in Text("• " + t).font(.system(size: 13.5)) }
            }
        }
    }
}

struct TranscriptView: View {
    let tf: TFile
    let query: String

    var body: some View {
        let order = Transcript.speakers(tf).filter { $0 != "You" }
        let turns = Transcript.turns(tf)
        let q = query.trimmingCharacters(in: .whitespaces)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if !q.isEmpty {
                    let n = turns.filter { $0.text.localizedCaseInsensitiveContains(q) }.count
                    Text(n == 0 ? "No matches for \"\(q)\"" : "\(n) \(n == 1 ? "match" : "matches") for \"\(q)\"").font(.system(size: 12)).foregroundColor(Theme.soft)
                }
                Spacer()
                HStack(spacing: -6) {
                    ForEach(Transcript.speakers(tf), id: \.self) { who in
                        Avatar(label: Transcript.label(who, tf), style: Avatar.style(who, order), size: 24, font: 10).overlay(Circle().stroke(Theme.linen, lineWidth: 2))
                    }
                }
            }.padding(.horizontal, 34).frame(height: 28)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(turns.enumerated()), id: \.offset) { _, t in
                        TurnRow(turn: t, tf: tf, order: order, query: q)
                    }
                }.padding(.horizontal, 34).padding(.bottom, 30)
            }
        }
    }
}

struct TurnRow: View {
    let turn: Turn, tf: TFile, order: [String], query: String
    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            Avatar(label: turn.label, style: Avatar.style(turn.who, order), size: 30, font: 11.5)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(turn.label).font(.system(size: 13, weight: .semibold))
                    Text(Transcript.stamp(turn.start)).font(.system(size: 11.5, design: .monospaced)).foregroundColor(Theme.soft)
                }
                Text(highlighted).font(.system(size: 14.5)).lineSpacing(3).frame(maxWidth: 560, alignment: .leading).textSelection(.enabled)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 13)
    }

    private var highlighted: AttributedString {
        var a = AttributedString(turn.text)
        guard !query.isEmpty else { return a }
        var search = turn.text.startIndex..<turn.text.endIndex
        while let r = turn.text.range(of: query, options: .caseInsensitive, range: search) {
            if let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) {
                a[lo..<hi].backgroundColor = NSColor(srgbRed: 0.812, green: 0.890, blue: 0.835, alpha: 1)
            }
            search = r.upperBound..<turn.text.endIndex
        }
        return a
    }
}

struct Avatar: View {
    struct StyleSpec { let fg: Color, bg: Color }
    let label: String
    let style: StyleSpec
    var size: CGFloat = 30
    var font: CGFloat = 11.5

    static func style(_ who: String, _ order: [String]) -> StyleSpec {
        if who == "You" { return StyleSpec(fg: .white, bg: Theme.green) }
        let palette = [StyleSpec(fg: Theme.blue, bg: Theme.blueTint), StyleSpec(fg: Theme.clay, bg: Theme.clayTint), StyleSpec(fg: Theme.plum, bg: Theme.plumTint)]
        return palette[(order.firstIndex(of: who) ?? 0) % palette.count]
    }
    private var initials: String {
        let words = label.split(separator: " ").prefix(2)
        return words.map { String($0.prefix(1)) }.joined().uppercased()
    }
    var body: some View {
        Text(initials).font(.system(size: font, weight: .bold)).foregroundColor(style.fg)
            .frame(width: size, height: size).background(Circle().fill(style.bg))
    }
}

// MARK: recording

struct RecordingPane: View {
    @ObservedObject var s = AppState.shared
    var body: some View {
        let rec = s.phase == .recording
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                if rec { Chip(text: "Recording", tint: Theme.rec, bg: Theme.recTint, dot: true) }
                else { Chip(text: s.phase == .starting ? "Starting" : "Saving", tint: Theme.amber, bg: Theme.amberTint) }
                if let t = s.startedAt { Text("Started at \(timeString(t))").font(.system(size: 12)).foregroundColor(Theme.soft) }
            }
            Text(clock(s.elapsed)).font(.system(size: 104, weight: .semibold, design: .rounded)).tracking(-4).monospacedDigit()
                .foregroundColor(Theme.rec).padding(.top, 22).minimumScaleFactor(0.5).lineLimit(1)
            Text(rec ? Copy.listening : (s.phase == .starting ? Copy.starting : Copy.saving))
                .font(.system(size: 15)).foregroundColor(Theme.soft).padding(.top, 14)
            if rec {
                TextField("Meeting name (optional)", text: $s.currentTitle).fieldBox().frame(maxWidth: 360).padding(.top, 16)
            }

            VStack(spacing: 0) {
                SourceRow(symbol: "display", title: "Screen", detail: "Your main display")
                SourceRow(symbol: "speaker.wave.2", title: "Call audio", detail: "Everyone else on the call")
                SourceRow(symbol: "mic", title: "Microphone", detail: "Your voice, labelled as You")
            }.padding(.vertical, 4).card().padding(.top, 26)

            HStack(spacing: 12) {
                Button { Task { await s.toggle() } } label: { HStack(spacing: 8) { Image(systemName: "stop.fill").font(.system(size: 11)); Text("Stop recording") } }
                    .buttonStyle(DangerButton()).disabled(!rec)
                Text("or press").font(.system(size: 12)).foregroundColor(Theme.soft); KeyCap(text: s.config.hotkeyLabel)
            }.padding(.top, 22)

            Spacer(minLength: 12)
            HStack(spacing: 22) {
                Label("Hidden from screen shares. Only you see this.", systemImage: "eye.slash")
                Label("Transcribed on your Mac, then uploaded", systemImage: "icloud.and.arrow.up")
            }.font(.system(size: 12)).foregroundColor(Theme.soft).labelStyle(.titleAndIcon).padding(.bottom, 20)
        }
        .padding(.horizontal, 40).padding(.top, 46)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RadialGradient(colors: [Theme.rec.opacity(0.07), .clear], center: .init(x: 0.3, y: 0), startRadius: 0, endRadius: 380))
    }
    private func timeString(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "h:mm a"; return f.string(from: d) }
}

struct SourceRow: View {
    let symbol: String, title: String, detail: String
    var body: some View {
        HStack(spacing: 12) {
            Tile(symbol: symbol, tint: Theme.greenDeep, bg: Theme.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundColor(Theme.soft)
            }
            Spacer()
            Chip(text: "On", tint: Theme.greenDeep, bg: Theme.tint)
        }.padding(.horizontal, 10).frame(height: 52)
    }
}
