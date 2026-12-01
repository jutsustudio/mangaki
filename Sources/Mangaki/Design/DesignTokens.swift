import SwiftUI
import UIKit

/// Palette follows the logo: warm ink surfaces, paper-coloured text and a
/// vermilion hanko accent. Neutrals carry a slight warm cast so the UI reads
/// as ink on paper rather than generic grey.
enum DesignColors {
    // Backgrounds — warm ink
    static let bgPrimary    = Color(hex: 0x121110)
    static let bgSecondary  = Color(hex: 0x1B1917)
    static let bgTertiary   = Color(hex: 0x24211E)
    static let bgElement    = Color(hex: 0x2C2925)
    static let bgCard       = Color(hex: 0x2A2622, alpha: 0.5)

    // Text — paper
    static let textPrimary   = Color(hex: 0xF2E8D9)
    static let textSecondary = Color(hex: 0xF2E8D9, alpha: 0.78)
    static let textTertiary  = Color(hex: 0xF2E8D9, alpha: 0.56)
    static let textDisabled  = Color(hex: 0xF2E8D9, alpha: 0.22)

    // Borders
    static let borderPrimary   = Color(hex: 0xF2E8D9, alpha: 0.09)
    static let borderSecondary = Color(hex: 0xF2E8D9, alpha: 0.05)

    // Accent — the hanko seal, lifted slightly so it keeps ~4.5:1 contrast
    // on the ink background when used for text and icons.
    static let accent        = Color(hex: 0xEC4E33)
    static let accentTint    = Color(hex: 0xEC4E33, alpha: 0.12)
    static let accentMuted   = Color(hex: 0xEC4E33, alpha: 0.24)

    // Brand (logo): paper, ink and the vermilion hanko seal.
    static let brandPaper = Color(hex: 0xF2E8D9)
    static let brandInk   = Color(hex: 0x141414)
    static let brandSeal  = Color(hex: 0xE0402B)

    // Semantic — kept apart from the vermilion accent: error leans pink,
    // success and warning are muted to sit on warm ink.
    static let error   = Color(hex: 0xFF5A6E)
    static let success = Color(hex: 0x5DBB63)
    static let warning = Color(hex: 0xF0B43C)
}

enum DesignSpacing {
    static let xs:   CGFloat = 4
    static let sm:   CGFloat = 8
    static let md:   CGFloat = 12
    static let lg:   CGFloat = 16
    static let xl:   CGFloat = 24
}

enum DesignRadius {
    static let sm:   CGFloat = 8
    static let md:   CGFloat = 12
    static let lg:   CGFloat = 16
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self = Color(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

extension UIColor {
    static var brandAccent: UIColor { UIColor(red: 0xEC/255, green: 0x4E/255, blue: 0x33/255, alpha: 1.0) }
    static var brandBackground: UIColor { UIColor(red: 0x12/255, green: 0x11/255, blue: 0x10/255, alpha: 1.0) }
    static var brandText: UIColor { UIColor(red: 0xF2/255, green: 0xE8/255, blue: 0xD9/255, alpha: 1.0) }
}
