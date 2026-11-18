import SwiftUI

/// Pip, drawn natively so it stays crisp at any size. Same geometry as the app icon and the design canvas (100 x 100 space).
struct Bird: View {
    var body: some View {
        Canvas { ctx, size in
            let s = min(size.width, size.height) / 100
            ctx.translateBy(x: (size.width - 100 * s) / 2, y: (size.height - 100 * s) / 2)
            ctx.scaleBy(x: s, y: s)

            func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, rotate: Double = 0) -> Path {
                var p = Path(ellipseIn: CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2))
                p = p.applying(CGAffineTransform(rotationAngle: rotate * .pi / 180)).applying(CGAffineTransform(translationX: cx, y: cy))
                return p
            }
            func vertical(_ top: UInt32, _ bottom: UInt32, _ y0: Double, _ y1: Double) -> GraphicsContext.Shading {
                .linearGradient(Gradient(colors: [Color(hex: top), Color(hex: bottom)]), startPoint: CGPoint(x: 50, y: y0), endPoint: CGPoint(x: 50, y: y1))
            }

            // ground shadow
            ctx.fill(ellipse(50, 90.5, 22, 3), with: .color(Color(hex: 0x16201A).opacity(0.13)))

            // feet
            var feet = Path()
            for x in [43.0, 57.0] {
                feet.move(to: CGPoint(x: x, y: 83)); feet.addLine(to: CGPoint(x: x, y: 89))
                feet.move(to: CGPoint(x: x - 2.5, y: 89.5)); feet.addLine(to: CGPoint(x: x + 2.5, y: 89.5))
            }
            ctx.stroke(feet, with: .color(Color(hex: 0xF2A63B)), style: StrokeStyle(lineWidth: 2.6, lineCap: .round))

            // tuft
            let crest = Color(hex: 0x2B7A4F)
            ctx.fill(ellipse(50, 24, 3.4, 8.5), with: .color(crest))
            ctx.fill(ellipse(43.5, 26.5, 3.2, 7.5, rotate: -28), with: .color(crest))
            ctx.fill(ellipse(56.5, 26.5, 3.2, 7.5, rotate: 28), with: .color(crest))

            // wings
            ctx.fill(ellipse(21, 58, 8, 15, rotate: 14), with: vertical(0x2F8A58, 0x1B5B3A, 43, 73))
            ctx.fill(ellipse(79, 58, 8, 15, rotate: -14), with: vertical(0x2F8A58, 0x1B5B3A, 43, 73))

            // body and belly
            ctx.fill(ellipse(50, 55, 31, 29), with: vertical(0x55BC80, 0x2B7A4F, 26, 84))
            ctx.fill(ellipse(50, 66, 19, 15), with: .color(Color(hex: 0xDDF0E1)))

            // cheeks
            ctx.fill(ellipse(30.5, 58, 5.2, 3.3), with: .color(Color(hex: 0xF7A1A8)))
            ctx.fill(ellipse(69.5, 58, 5.2, 3.3), with: .color(Color(hex: 0xF7A1A8)))

            // eyes with sparkles
            for cx in [39.0, 61.0] {
                ctx.fill(ellipse(cx, 49, 6.4, 6.4), with: .color(Color(hex: 0x16201A)))
                ctx.fill(ellipse(cx + 2.2, 46.6, 2.4, 2.4), with: .color(.white))
                ctx.fill(ellipse(cx - 1.8, 51.6, 1.1, 1.1), with: .color(.white.opacity(0.9)))
            }

            // beak
            var beak = Path()
            beak.move(to: CGPoint(x: 45.8, y: 56))
            beak.addQuadCurve(to: CGPoint(x: 54.2, y: 56), control: CGPoint(x: 50, y: 53.8))
            beak.addQuadCurve(to: CGPoint(x: 50, y: 63), control: CGPoint(x: 53.4, y: 61.6))
            beak.addQuadCurve(to: CGPoint(x: 45.8, y: 56), control: CGPoint(x: 46.6, y: 61.6))
            beak.closeSubpath()
            ctx.fill(beak, with: .color(Color(hex: 0xF2A63B)))
        }
        .accessibilityLabel("Pip, a small green parrot")
    }
}

/// Pip on the cream squircle: the app mark used in the sidebar and on first run.
struct BirdMark: View {
    var size: CGFloat = 30
    var birdScale: CGFloat = 0.9
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(LinearGradient(colors: [Color(hex: 0xFDFDF9), Color(hex: 0xE8E4D0)], startPoint: .top, endPoint: .bottom))
            Bird().frame(width: size * birdScale, height: size * birdScale)
        }
        .frame(width: size, height: size)
        .shadow(color: Color.black.opacity(0.16), radius: size * 0.05, y: size * 0.03)
    }
}
