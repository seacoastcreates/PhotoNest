import SwiftUI
import Photos

/// Chooses the first screen from the state of photo access.
struct RootView: View {
    @EnvironmentObject private var engine: NestEngine

    var body: some View {
        Group {
            switch engine.authorization {
            case .authorized, .limited:
                HomeView()
            case .notDetermined:
                WelcomeView()
            default:
                AccessNeededView()
            }
        }
        .preferredColorScheme(.dark)
        .tint(AppTheme.primaryAccent)
    }
}

/// First launch: say what the app does and what it does not do, then ask for access.
struct WelcomeView: View {
    @EnvironmentObject private var engine: NestEngine

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 120)
                    .accessibilityHidden(true)

                VStack(spacing: 10) {
                    Text("PhotoNester")
                        .font(AppTheme.largeTitle)
                    Text("Your photos, gathered into nests that name themselves.")
                        .font(AppTheme.body)
                        .foregroundStyle(AppTheme.secondaryText)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 18) {
                    promise("sparkles", "Finds the groups on its own",
                            "No settings to tune. PhotoNester looks at what your photos have in common and decides how many nests there are.")
                    promise("lock.shield", "Stays on your \(Device.name)",
                            "Every photo is analyzed on this device. Nothing is uploaded, ever.")
                    promise("hand.raised", "Changes nothing without asking",
                            "Nests live in the app. Your library is only touched when you choose to save a nest as an album.")
                }
                .glassCardStyle()

                Button("Choose Photos to Nest") {
                    Task { await engine.requestAccess() }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .padding(24)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(.white)
        .nestBackground()
    }

    private func promise(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(AppTheme.primaryAccent)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(AppTheme.headline)
                Text(detail)
                    .font(AppTheme.caption)
                    .foregroundStyle(AppTheme.secondaryText)
            }
        }
    }
}

/// Access was denied or is restricted: explain and offer the way to Settings.
struct AccessNeededView: View {
    @EnvironmentObject private var engine: NestEngine
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 52))
                .foregroundStyle(AppTheme.primaryAccent)
                .accessibilityHidden(true)
            Text("PhotoNester can't see your photos")
                .font(AppTheme.title)
                .multilineTextAlignment(.center)
            Text(engine.authorization == .restricted
                 ? "Photo access is restricted on this \(Device.name), so there is nothing to nest."
                 : "Allow photo access in Settings to build your nests. Photos are analyzed on this \(Device.name) and never uploaded.")
                .font(AppTheme.body)
                .foregroundStyle(AppTheme.secondaryText)
                .multilineTextAlignment(.center)
            if engine.authorization != .restricted {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(PrimaryButtonStyle())
            }
        }
        .padding(28)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(AppTheme.backgroundGradient.ignoresSafeArea())
    }
}
