import SwiftUI
import Photos

/// Chooses the first screen from the state of photo access.
struct RootView: View {
    @EnvironmentObject private var engine: NestEngine

    @State private var showingSplash = true

    var body: some View {
        ZStack {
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
            if showingSplash {
                SplashView {
                    withAnimation(.easeInOut(duration: 0.35)) { showingSplash = false }
                }
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .preferredColorScheme(.dark)
        .tint(AppTheme.primaryAccent)
    }
}

/// The logo, shown briefly each time the app opens.
struct SplashView: View {
    @State private var isAnimating = false
    var onFinished: () -> Void

    var body: some View {
        ZStack {
            AppTheme.backgroundGradient.ignoresSafeArea()
            VStack(spacing: 24) {
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 220, height: 220)
                    .scaleEffect(isAnimating ? 1.0 : 0.92)
                    .shadow(color: AppTheme.primaryAccent.opacity(0.45), radius: 22, y: 12)
                    .accessibilityHidden(true)
                VStack(spacing: 8) {
                    Text("PhotoNester")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                    Text("Nests for every moment")
                        .font(AppTheme.body)
                        .foregroundStyle(AppTheme.secondaryText)
                }
            }
            .opacity(isAnimating ? 1 : 0)
            .padding(40)
        }
        .foregroundStyle(.white)
        .onAppear {
            withAnimation(.easeOut(duration: 0.7)) { isAnimating = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { onFinished() }
        }
    }
}

/// The logo and name, as the header of a start page.
struct LogoHeader: View {
    var tagline: String

    var body: some View {
        VStack(spacing: 14) {
            Image("Logo")
                .resizable()
                .scaledToFit()
                .frame(height: 140)
                .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                .accessibilityHidden(true)
            Text("PhotoNester")
                .font(AppTheme.largeTitle)
            Text(tagline)
                .font(AppTheme.body)
                .foregroundStyle(AppTheme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}

/// First launch: say what the app does and what it does not do, then ask for access.
struct WelcomeView: View {
    @EnvironmentObject private var engine: NestEngine

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                LogoHeader(tagline: "Your photos, gathered into nests that name themselves.")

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
