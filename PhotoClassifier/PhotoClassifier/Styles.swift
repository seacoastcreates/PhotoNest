import SwiftUI

/// What kind of device this is, for wording and grid sizes.
enum Device {
    static let isPad = UIDevice.current.userInterfaceIdiom == .pad
    static let name = isPad ? "iPad" : "iPhone"
    /// Nest cards on the home screen.
    static let cardColumns = [GridItem(.adaptive(minimum: isPad ? 220 : 150, maximum: isPad ? 320 : 240), spacing: isPad ? 24 : 16, alignment: .top)]
    /// Photo tiles inside a nest.
    static let photoColumns = [GridItem(.adaptive(minimum: isPad ? 150 : 100, maximum: isPad ? 230 : 160), spacing: 3)]
}

struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppTheme.button)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(AppTheme.primaryAccent.opacity(isEnabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .foregroundStyle(.white)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(AppTheme.button)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(AppTheme.surfaceBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(AppTheme.hairline))
            .foregroundStyle(.white)
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension View {
    func glassCardStyle() -> some View {
        self
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(AppTheme.hairline))
    }

    /// The app's dark gradient behind a scrolling screen.
    func nestBackground() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(AppTheme.backgroundGradient.ignoresSafeArea())
    }
}

enum NestFormat {
    static func photos(_ count: Int) -> String {
        count == 1 ? "1 photo" : "\(count.formatted()) photos"
    }

    /// "Mar 2024 – Jun 2026", or a single month when the nest sits inside one.
    static func dateRange(_ start: Date?, _ end: Date?) -> String? {
        guard let start, let end else { return nil }
        let style = Date.FormatStyle().month(.abbreviated).year()
        let first = start.formatted(style), last = end.formatted(style)
        return first == last ? first : "\(first) – \(last)"
    }

    static func duration(_ seconds: Double) -> String {
        if seconds < 60 { return "Less than a minute left" }
        let minutes = Int((seconds / 60).rounded())
        return minutes == 1 ? "About 1 minute left" : "About \(minutes) minutes left"
    }
}
