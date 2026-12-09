import SwiftUI

/// Pixel-art agent pet (a small crab-like invader) plus a status glyph, animated on a shared clock.
/// Sprites are drawn on a grid: "X" body, "b" bright, "k" black, "d" dim, "." empty.
struct PixelPet: View {
    var mood: PetMood
    var cell: CGFloat = 2.5
    var showGlyph = true
    var glow = true

    var body: some View {
        // 8 fps only while there is something to show; idle and ended pets are static, so the
        // always-on island costs nothing between turns.
        TimelineView(.animation(minimumInterval: 1.0 / 8.0, paused: !mood.animates)) { ctx in
            let tick = Int(ctx.date.timeIntervalSinceReferenceDate * 8)
            HStack(alignment: .center, spacing: cell * 2) {
                sprite(Sprites.pet(mood: mood, tick: tick), offset: Sprites.petOffset(mood: mood, tick: tick))
                if showGlyph {
                    sprite(Sprites.glyph(mood: mood, tick: tick), offset: .zero)
                }
            }
            .shadow(color: glow && mood != .ended ? mood.color.opacity(0.9) : .clear, radius: cell * 1.2)
        }
        .accessibilityHidden(true)
    }

    private func sprite(_ rows: [String], offset: CGSize) -> some View {
        let w = CGFloat(rows.map(\.count).max() ?? 0) * cell
        let h = CGFloat(rows.count) * cell
        return Canvas { ctx, _ in
            for (y, row) in rows.enumerated() {
                for (x, ch) in row.enumerated() {
                    let color: Color?
                    switch ch {
                    case "X": color = mood.color
                    case "b": color = mood.bright
                    case "k": color = .black
                    case "d": color = mood.color.opacity(0.35)
                    case "w": color = .white
                    default: color = nil
                    }
                    if let color {
                        let r = CGRect(x: CGFloat(x) * cell + offset.width * cell,
                                       y: CGFloat(y) * cell + offset.height * cell,
                                       width: cell, height: cell)
                        ctx.fill(Path(r), with: .color(color))
                    }
                }
            }
        }
        .frame(width: w, height: h)
    }
}

extension PetMood {
    var animates: Bool { self == .working || self == .needsYou || self == .compacting }
}

enum Sprites {
    // Base body (6×4) — matches the island's idle invader silhouette.
    static let base = [
        ".b..b.",
        "XkXXkX",
        "XXXXXX",
        ".XX.XX",
    ]
    static let walkB = [
        ".b..b.",
        "XkXXkX",
        "XXXXXX",
        "XX.XX.",
    ]
    static let blink = [
        "......",
        "XXXXXX",
        "XXXXXX",
        ".XX.XX",
    ]
    static let armsUp = [
        "b....b",
        "XkXXkX",
        "XXXXXX",
        ".XX.XX",
    ]

    static func pet(mood: PetMood, tick: Int) -> [String] {
        switch mood {
        case .working:
            return tick % 4 < 2 ? base : walkB
        case .needsYou:
            return (tick / 2) % 2 == 0 ? armsUp : base
        case .done:
            return tick % 26 == 0 ? blink : base
        case .compacting:
            return (tick / 3) % 2 == 0 ? base : ["......", ".b..b.", "XkXXkX", "XXXXXX"]
        case .ended:
            return blink
        }
    }

    static func petOffset(mood: PetMood, tick: Int) -> CGSize {
        switch mood {
        case .working: return CGSize(width: 0, height: tick % 4 < 2 ? 0 : -0.5)
        case .needsYou:
            // A short shake burst every ~2 s.
            let phase = tick % 16
            return CGSize(width: phase < 6 ? (phase % 2 == 0 ? -0.5 : 0.5) : 0, height: 0)
        default: return .zero
        }
    }

    static func glyph(mood: PetMood, tick: Int) -> [String] {
        switch mood {
        case .working:
            // Spinning plus: arms light up in turn.
            let frames = [
                [".b.", "dXd", ".d."],
                [".d.", "dXb", ".d."],
                [".d.", "dXd", ".b."],
                [".d.", "bXd", ".d."],
            ]
            return frames[(tick / 2) % 4]
        case .needsYou:
            let q = ["XXX", "..X", ".XX", "...", ".X."]
            return (tick / 4) % 2 == 0 ? q : ["bbb", "..b", ".bb", "...", ".b."]
        case .done:
            return ["X", "X", "X", "X"]
        case .compacting:
            return (tick / 2) % 2 == 0 ? ["X.X", ".X.", "X.X"] : [".X.", "X.X", ".X."]
        case .ended:
            return ["X", "X"]
        }
    }
}
