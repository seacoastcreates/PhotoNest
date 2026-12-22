import SwiftUI

enum AppTheme {
    static let backgroundGradient = LinearGradient(
        colors: [Color(red: 0.05, green: 0.08, blue: 0.18), Color(red: 0.11, green: 0.18, blue: 0.32)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let cardBackground = Color.white.opacity(0.10)
    static let surfaceBackground = Color.white.opacity(0.08)
    static let hairline = Color.white.opacity(0.16)
    static let primaryAccent = Color(red: 0.36, green: 0.62, blue: 0.99)
    static let danger = Color(red: 0.96, green: 0.36, blue: 0.36)
    static let secondaryText = Color.white.opacity(0.68)

    // Fonts follow the system text styles, so they scale with the user's text size setting.
    static let largeTitle = Font.system(.largeTitle, design: .rounded).weight(.bold)
    static let title = Font.system(.title2, design: .rounded).weight(.semibold)
    static let headline = Font.system(.headline, design: .rounded)
    static let body = Font.system(.body, design: .rounded)
    static let caption = Font.system(.footnote, design: .rounded)
    static let button = Font.system(.headline, design: .rounded)
}
