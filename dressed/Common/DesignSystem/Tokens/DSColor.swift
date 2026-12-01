import SwiftUI

// Values from the dressed-design Figma mockups (closet, for u, friends, share to dressed).
// The mockups are light mode only; dark-mode values are TBD.
enum DSColor {
    // Brand
    // White on brand is 3.05:1, under WCAG AA for small text; kept by product decision (Dec 1, 2026).
    static let brand = Color(hex: 0x9D83EB)

    // Soft colour clouds behind the try-on generating animation
    static let auroraSky = Color(hex: 0xDCEBFA)
    static let auroraBlue = Color(hex: 0x9FB8F5)
    static let auroraLilac = Color(hex: 0xC9BDF7)
    static let auroraPeach = Color(hex: 0xF8DCD3)

    // Text
    static let textPrimary = Color.black
    static let textStrong = Color(hex: 0x222222)
    static let textMuted = Color(hex: 0x6B6B6B) // 5.3:1 on white; secondary lines, empty states
    static let textPlaceholder = Color(hex: 0xBDBDBD)
    static let iconMuted = Color(hex: 0x6D6D6D) // inactive tabs, circle-button icons
    static let iconSubtle = Color(hex: 0x949494) // ••• menus: quiet but 3:1 on white

    // Surfaces
    static let background = Color.white
    static let tile = Color(hex: 0xF2F2F2)
    static let thumbnail = Color(hex: 0xF2F2F2) // same as `tile`
    static let raised = Color(hex: 0xF8F8F8)
    static let pressed = Color(hex: 0xE9E9E9)
    static let secondaryFill = Color(hex: 0xE6E6E6) // neutral, to sit beside the grey tiles and rows
    static let glass = Color.white.opacity(0.85)
    static let scrim = Color.black.opacity(0.3) // dims the screen behind the search sheet (976:162)
    static let cameraBar = Color.white.opacity(0.4) // translucent control bar over the camera

    // Strokes
    static let pressedBorder = Color(hex: 0xDDDDDD)
    static let fieldBorder = Color(hex: 0xE0E0E0)
    static let divider = Color(hex: 0xEBEBEB)

    // Semantic
    static let destructive = Color(hex: 0xD93025) // validation and error states
    static let warning = Color(hex: 0xB45309) // missing pieces and other non-blocking notices
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}
