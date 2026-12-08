import SwiftUI
import UIKit

extension Color {
    static let scanCanvas = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor.systemGroupedBackground.resolvedColor(with: traits)
        }
        return UIColor(red: 248 / 255.0, green: 249 / 255.0, blue: 252 / 255.0, alpha: 1)
    })

    /// Foreground for text and glyphs drawn on an `accentColor` fill (prominent buttons, badges,
    /// handles). White on light-mode indigo, deep navy on the lighter dark-mode indigo.
    /// Resolved using the same appearance as AccentColor.colorset.
    static let onAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0x13 / 255.0, green: 0x1A / 255.0, blue: 0x33 / 255.0, alpha: 1)
            : .white
    })
}
