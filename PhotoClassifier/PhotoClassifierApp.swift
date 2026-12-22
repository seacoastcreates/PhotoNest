import SwiftUI

@main
struct PhotoClassifierApp: App {
    @StateObject private var engine = NestEngine()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(engine)
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active { engine.appBecameActive() }
                }
        }
    }
}
