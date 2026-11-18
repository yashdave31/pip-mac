import SwiftUI
import AppKit

/// "Recording shortcut" row: click, press the keys you want, done. Needs at least one of ⌃ ⌥ ⌘ so normal typing never triggers it.
struct HotkeyRecorder: View {
    @Binding var key: Int
    @Binding var mods: Int
    @Binding var label: String
    @State private var listening = false
    @State private var monitor: Any?
    @State private var hint: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Button(action: { listening ? stop() : start() }) {
                    Text(listening ? "Press the new shortcut…" : label)
                        .font(.system(size: 13, weight: .semibold, design: .rounded)).frame(minWidth: 150)
                }.buttonStyle(SoftButton())
                if label != "⌃⌥R" || key != 15 { Button("Reset to ⌃⌥R") { key = 15; mods = 6144; label = "⌃⌥R"; hint = nil }.buttonStyle(.link) }
            }
            if let hint { Text(hint).font(.system(size: 11.5)).foregroundColor(Theme.rec) }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        hint = nil; listening = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { stop(); return nil }                      // Esc cancels
            var m = 0
            if e.modifierFlags.contains(.control) { m |= 4096 }
            if e.modifierFlags.contains(.option) { m |= 2048 }
            if e.modifierFlags.contains(.shift) { m |= 512 }
            if e.modifierFlags.contains(.command) { m |= 256 }
            guard m & (4096 | 2048 | 256) != 0 else { hint = "Include ⌃, ⌥ or ⌘, so typing never starts a recording."; return nil }
            key = Int(e.keyCode); mods = m
            label = Self.label(keyCode: e.keyCode, mods: m, chars: e.charactersIgnoringModifiers)
            stop(); return nil
        }
    }
    private func stop() { if let m = monitor { NSEvent.removeMonitor(m) }; monitor = nil; listening = false }

    static func label(keyCode: UInt16, mods: Int, chars: String?) -> String {
        let special: [UInt16: String] = [49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12"]
        let k = special[keyCode] ?? (chars?.uppercased() ?? "?")
        return (mods & 4096 != 0 ? "⌃" : "") + (mods & 2048 != 0 ? "⌥" : "") + (mods & 512 != 0 ? "⇧" : "") + (mods & 256 != 0 ? "⌘" : "") + k
    }
}
