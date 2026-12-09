import AppKit
import CoreText
import SwiftUI

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }
}

/// Design tokens observed in the shipped app and its product imagery.
enum Theme {
    static let idle = Color(hex: 0x22C55E)
    static let idleBright = Color(hex: 0x4ADE80)
    static let work = Color(hex: 0x3B82F6)
    static let workBright = Color(hex: 0x60A5FA)
    static let alert = Color(hex: 0xF97316)
    static let alertBright = Color(hex: 0xFB923C)
    static let question = Color(hex: 0x06B6D4)
    static let questionBright = Color(hex: 0x22D3EE)
    static let explore = Color(hex: 0xA855F7)
    static let ended = Color(hex: 0x737373)
    static let usageGreen = Color(.sRGB, red: 87 / 255, green: 217 / 255, blue: 119 / 255)
    static let claudeOrange = Color(hex: 0xD97757)
    static let claudeMark = Color(hex: 0xE8833F)
    static let bypassRed = Color(hex: 0xB62B2B)

    /// Text ladder: every label in the notch uses one of these four steps.
    static let primaryText = Color.white.opacity(0.92)
    static let secondaryText = Color.white.opacity(0.62)
    static let tertiaryText = Color.white.opacity(0.44)
    static let quaternaryText = Color.white.opacity(0.3)
    static let tagBackground = Color.white.opacity(0.10)
    static let cardHover = Color.white.opacity(0.06)
    static let insetBackground = Color(hex: 0x161616)
    static let insetHeader = Color(hex: 0x1E1E1E)
    static let hairline = Color.white.opacity(0.08)

    /// Island resize curve — CSS cubic-bezier(0.175, 0.885, 0.32, 1.1) over 0.5 s, a slight overshoot.
    static let islandSpring = Animation.spring(response: 0.42, dampingFraction: 0.78, blendDuration: 0.1)
    /// Content layers: opacity .25s, blur .3s, scale .35s spring; incoming layer delayed 0.06 s.
    static let layerIn = Animation.spring(response: 0.35, dampingFraction: 0.86).delay(0.06)
    static let layerOut = Animation.easeOut(duration: 0.2)

    // NotchNook shell tokens (observed in the vendor's live notch demo).
    /// Notch opening / resizing between sections: spring, visual duration 0.5 s, bounce 0.36.
    static let nookOpen = Animation.spring(duration: 0.5, bounce: 0.36)
    /// Notch closing: 0.4 s, no bounce.
    static let nookClose = Animation.spring(duration: 0.4, bounce: 0)
    /// Section content and tab highlight: 0.36 s, bounce 0.12.
    static let nookContent = Animation.spring(duration: 0.36, bounce: 0.12)
    /// Wing items popping out of the collapsed notch: 0.45 s, bounce 0.3, after 0.12 s.
    static let nookWing = Animation.spring(duration: 0.45, bounce: 0.3).delay(0.12)
    /// Pressed buttons shrink to 0.88 with a quick bouncy spring.
    static let nookPress = Animation.spring(duration: 0.2, bounce: 0.4)
    /// Pressing the collapsed notch: fast, no bounce.
    static let nookSquash = Animation.spring(duration: 0.18, bounce: 0)

    static let focusOrange = Color(.sRGB, red: 255 / 255, green: 158 / 255, blue: 10 / 255)
    static let breakBlue = Color(.sRGB, red: 10 / 255, green: 133 / 255, blue: 255 / 255)
    static let todayRed = Color(hex: 0xEF5B4C)
    static let danger = Color(hex: 0xEF4444)
    /// Widget tiles inside the black notch.
    static let tile = Color.white.opacity(0.07)
    static let tileHover = Color.white.opacity(0.11)

    static func pixelFont(_ size: CGFloat) -> Font {
        FontLoader.departureAvailable ? .custom("Departure Mono", size: size) : .system(size: size, design: .monospaced)
    }
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

enum FontLoader {
    static private(set) var departureAvailable = false
    static func registerBundledFonts() {
        let candidates = [
            Bundle.main.url(forResource: "DepartureMono-Regular", withExtension: "otf", subdirectory: "Fonts"),
            Bundle.main.url(forResource: "DepartureMono-Regular", withExtension: "otf"),
        ].compactMap { $0 }
        for url in candidates {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            departureAvailable = true
            return
        }
    }
}
