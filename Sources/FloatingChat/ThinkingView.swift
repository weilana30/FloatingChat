import SwiftUI

/// Warm glowing orbs drifting like a lava lamp, with a shimmering status verb.
struct ThinkingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    private static let verbs = ["Pondering", "Sketching", "Connecting dots", "Stirring ideas", "Mixing colors", "Following a hunch", "Almost there"]
    private static let hues: [(Double, Double)] = [(0.04, 0.75), (0.07, 0.85), (0.10, 0.9), (0.95, 0.6), (0.12, 0.8)]   // coral, orange, amber, rose, gold
    private let start = Date.timeIntervalSinceReferenceDate

    var body: some View {
        TimelineView(.animation(minimumInterval: reduceMotion ? 0.25 : 1 / 60)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 6) {
                orbs(t).frame(width: 72, height: 30)
                verb(t)
                Spacer(minLength: 0)
            }
        }
        .frame(height: 30)
        .accessibilityLabel("Thinking")
    }

    private func orbs(_ t: Double) -> some View {
        Canvas { c, size in
            if reduceMotion {   // simple pulse
                let a = 0.55 + 0.35 * sin(t * 2.5)
                c.fill(Path(ellipseIn: CGRect(x: size.width / 2 - 9, y: size.height / 2 - 9, width: 18, height: 18)), with: .color(Color(hue: 0.07, saturation: 0.8, brightness: 0.95).opacity(a)))
                return
            }
            c.addFilter(.blur(radius: 3.2))
            c.drawLayer { l in
                for (i, h) in Self.hues.enumerated() {
                    let f = Double(i)
                    let x = size.width / 2 + sin(t * (0.9 + f * 0.37) + f * 1.7) * (size.width * 0.27)
                    let y = size.height / 2 + cos(t * (1.3 + f * 0.29) + f * 2.3) * (size.height * 0.2)
                    let r = 5.5 + 2 * sin(t * (1.1 + f * 0.2) + f)
                    l.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                           with: .color(Color(hue: h.0, saturation: h.1, brightness: scheme == .dark ? 1 : 0.95).opacity(0.85)))
                }
            }
        }
    }

    private func verb(_ t: Double) -> some View {
        let period = 2.0
        let i = Int((t - start) / period) % Self.verbs.count
        let phase = ((t - start) / period).truncatingRemainder(dividingBy: 1)
        let fade = reduceMotion ? 1 : min(1, phase * 6, (1 - phase) * 6)
        let text = Text(Self.verbs[i] + "\u{2026}").font(.system(size: 12, weight: .medium))
        return text.foregroundStyle(.secondary)
            .overlay {
                if !reduceMotion {
                    GeometryReader { g in
                        let x = (CGFloat((t * 0.55).truncatingRemainder(dividingBy: 1)) * 2 - 0.5) * g.size.width
                        LinearGradient(colors: [.clear, Color.primary.opacity(0.9), .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: g.size.width * 0.5).offset(x: x - g.size.width * 0.25)
                    }
                    .mask(text)
                }
            }
            .opacity(0.35 + 0.65 * fade)
            .fixedSize()
    }
}
