import SwiftUI

// Pip design tokens: warm linen neutrals, one green, red only while recording.
// Shape rule: buttons and chips are capsules, cards 14, inputs and tiles 10. Text pairs are >= 4.5:1.

enum Theme {
    static let oat       = Color(hex: 0xECEADF)   // sidebar
    static let linen     = Color(hex: 0xF8F7F1)   // content
    static let card      = Color(hex: 0xFDFDF9)   // raised surfaces
    static let line      = Color(hex: 0xDEDCCD)
    static let line2     = Color(hex: 0xE9E7DA)
    static let ink       = Color(hex: 0x16201A)
    static let soft      = Color(hex: 0x596257)
    static let green     = Color(hex: 0x2B7A4F)
    static let greenDeep = Color(hex: 0x174A31)
    static let tint      = Color(hex: 0xE1EEE4)
    static let tint2     = Color(hex: 0xCFE3D5)
    static let rec       = Color(hex: 0xC2372D)
    static let recTint   = Color(hex: 0xF6E2DF)
    static let amber     = Color(hex: 0x8A5A0C)
    static let amberTint = Color(hex: 0xF4E8CF)
    static let blue      = Color(hex: 0x3B5F8F)
    static let blueTint  = Color(hex: 0xE1E8F2)
    static let clay      = Color(hex: 0x9A4E34)
    static let clayTint  = Color(hex: 0xF2E1D9)
    static let plum      = Color(hex: 0x6B4A7A)
    static let plumTint  = Color(hex: 0xEBE2F0)
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}

// MARK: motion. One critically damped spring (no bounce); Reduce Motion becomes a short fade.

enum Motion {
    static func move(_ reduce: Bool) -> Animation { reduce ? .easeInOut(duration: 0.12) : .spring(response: 0.4, dampingFraction: 1.0) }
    static func press(_ reduce: Bool) -> Animation { reduce ? .easeOut(duration: 0.06) : .spring(response: 0.22, dampingFraction: 1.0) }
    static let fade = Animation.easeInOut(duration: 0.2)
}

// MARK: surfaces

struct Card: ViewModifier {
    var radius: CGFloat = 14
    var depth: CGFloat = 1
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .shadow(color: Color(hex: 0x4A3F28).opacity(0.06 * depth), radius: 8 * depth, y: 3 * depth)
    }
}
extension View { func card(radius: CGFloat = 14, depth: CGFloat = 1) -> some View { modifier(Card(radius: radius, depth: depth)) } }

// MARK: buttons (feedback on pointer-down, spring back on release)

struct SolidButton: ButtonStyle {
    var large = false
    @Environment(\.accessibilityReduceMotion) var rm
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: large ? 13.5 : 12.5, weight: .semibold)).foregroundColor(.white)
            .padding(.horizontal, large ? 18 : 14).frame(height: large ? 36 : 30)
            .background(Capsule().fill(LinearGradient(colors: [Color(hex: 0x349160), Theme.green], startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            .shadow(color: Theme.greenDeep.opacity(0.30), radius: 2, y: 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Motion.press(rm), value: configuration.isPressed)
    }
}
struct DangerButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var rm
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13.5, weight: .semibold)).foregroundColor(.white)
            .padding(.horizontal, 18).frame(height: 36)
            .background(Capsule().fill(LinearGradient(colors: [Color(hex: 0xDC5A4F), Theme.rec], startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            .brightness(configuration.isPressed ? -0.06 : 0)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Motion.press(rm), value: configuration.isPressed)
    }
}
struct SoftButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var rm
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12.5, weight: .semibold)).foregroundColor(Theme.greenDeep)
            .padding(.horizontal, 14).frame(height: 30)
            .background(Capsule().fill(Theme.tint))
            .scaleEffect(configuration.isPressed ? 0.96 : 1).opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Motion.press(rm), value: configuration.isPressed)
    }
}
struct GhostButton: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var rm
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 12.5, weight: .semibold)).foregroundColor(Theme.ink)
            .padding(.horizontal, 14).frame(height: 30)
            .background(Capsule().fill(Theme.card))
            .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.96 : 1).opacity(configuration.isPressed ? 0.8 : 1)
            .animation(Motion.press(rm), value: configuration.isPressed)
    }
}
struct IconButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { IconBody(configuration: configuration) }
    struct IconBody: View {
        let configuration: ButtonStyle.Configuration
        @State private var hover = false
        @Environment(\.accessibilityReduceMotion) var rm
        var body: some View {
            configuration.label.font(.system(size: 13, weight: .medium))
                .foregroundColor(hover ? Theme.greenDeep : Theme.soft)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Theme.tint.opacity(configuration.isPressed ? 1 : (hover ? 0.7 : 0))))
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .contentShape(Circle())
                .onHover { hover = $0 }
                .animation(Motion.press(rm), value: configuration.isPressed)
                .animation(Motion.fade, value: hover)
        }
    }
}
struct PressScale: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var rm
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(configuration.isPressed ? 0.94 : 1).animation(Motion.press(rm), value: configuration.isPressed)
    }
}

// MARK: small pieces

struct Chip: View {
    let text: String, tint: Color, bg: Color
    var icon: String? = nil
    var dot = false
    var body: some View {
        HStack(spacing: 5) {
            if dot { Circle().fill(tint).frame(width: 6, height: 6) }
            if let icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
            Text(text).font(.system(size: 11.5, weight: .semibold))
        }
        .foregroundColor(tint).padding(.horizontal, 9).frame(height: 22)
        .background(Capsule().fill(bg))
    }
}

struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundColor(Theme.soft)
            .padding(.horizontal, 6).frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
            .shadow(color: Theme.line, radius: 0, y: 1)
    }
}

struct Tile: View {
    let symbol: String, tint: Color, bg: Color
    var size: CGFloat = 34
    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.42, weight: .semibold)).foregroundColor(tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(bg))
    }
}

/// Labels sit above inputs.
struct Labeled<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.system(size: 12, weight: .semibold))
            content
        }
    }
}

/// Segmented control in the Pip style.
struct Segmented<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let (value, label) = options[i]
                Text(label).font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(selection == value ? Theme.ink : Theme.soft)
                    .frame(maxWidth: .infinity).frame(height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selection == value ? Theme.card : .clear)
                            .shadow(color: Color.black.opacity(selection == value ? 0.10 : 0), radius: 1.5, y: 1)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture { selection = value }
            }
        }
        .padding(3).background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.black.opacity(0.06)))
    }
}
