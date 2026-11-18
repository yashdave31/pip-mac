import SwiftUI

// First run: three things, then Pip is ready. Closes itself once screen recording and the microphone are allowed.

struct SetupView: View {
    @ObservedObject var s = AppState.shared
    @State private var showSettings = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    BirdMark(size: 30)
                    Text("Pip").font(.system(size: 17, weight: .semibold)).tracking(-0.35)
                }.frame(height: 34).padding(.top, 46)

                Text("Three quick things, then Pip's all ears.")
                    .font(.system(size: 36, weight: .semibold)).tracking(-1.1).lineSpacing(-2)
                    .frame(maxWidth: 400, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.top, 50)
                Text("Takes about two minutes. Nothing records until you press the green button.")
                    .font(.system(size: 15)).foregroundColor(Theme.soft).frame(maxWidth: 380, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding(.top, 14)

                VStack(spacing: 0) {
                    SetupRow(symbol: "display", title: "Screen recording", detail: "So Pip can see the call", done: s.screenOK, active: !s.screenOK, button: "Allow") { s.requestScreen() }
                    SetupRow(symbol: "mic", title: "Microphone", detail: "So Pip can tell your voice from theirs", done: s.micOK, active: s.screenOK && !s.micOK, button: "Allow") { s.requestMic() }
                    SetupRow(symbol: "icloud.and.arrow.up", title: "Storage", detail: "A Google Cloud or S3 bucket you own", done: s.uploadReady, active: false, button: "Connect") { showSettings = true }
                }.padding(.vertical, 4).card().padding(.top, 28)

                Spacer(minLength: 12)
                HStack(spacing: 14) {
                    Button("Skip for now") { s.skipSetup() }.buttonStyle(GhostButton())
                    Text("Change any of this later in settings.").font(.system(size: 12)).foregroundColor(Theme.soft)
                }
            }
            .padding(.horizontal, 54).padding(.bottom, 40).frame(width: 520, alignment: .leading)

            ZStack {
                LinearGradient(colors: [Color(hex: 0xE4EFE6), Theme.oat], startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [Theme.tint2, .clear], center: .init(x: 0.5, y: 0.38), startRadius: 0, endRadius: 260)
                VStack(spacing: 0) {
                    BirdMark(size: 168, birdScale: 0.76).shadow(color: Theme.greenDeep.opacity(0.24), radius: 24, y: 18)
                    VStack(alignment: .leading, spacing: 13) {
                        Point("Records your screen, the call and your mic")
                        Point("Transcribes on your Mac. Nothing leaves it.")
                        Point("Saves to a bucket you own. Pip never sees it.")
                    }.padding(.top, 40)
                }
            }
            .overlay(Rectangle().fill(Theme.line).frame(width: 1), alignment: .leading)
        }
        .sheet(isPresented: $showSettings) { SettingsView(close: { showSettings = false }) }
    }
}

struct Point: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        HStack(spacing: 10) { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundColor(Theme.green); Text(text).font(.system(size: 14)) }
    }
}

struct SetupRow: View {
    let symbol: String, title: String, detail: String
    let done: Bool, active: Bool
    let button: String
    let action: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Tile(symbol: done ? "checkmark" : symbol, tint: done || active ? Theme.greenDeep : Theme.soft, bg: done || active ? Theme.tint : Color.black.opacity(0.07), size: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(done ? "Done" : detail).font(.system(size: 12)).foregroundColor(Theme.soft)
            }
            Spacer(minLength: 8)
            if done { Chip(text: "Done", tint: Theme.greenDeep, bg: Theme.tint) }
            else if active { Button(button, action: action).buttonStyle(SolidButton()) }
            else { Button(button, action: action).buttonStyle(GhostButton()) }
        }
        .padding(.horizontal, 10).frame(height: 62)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(active ? Theme.linen : .clear))
    }
}
