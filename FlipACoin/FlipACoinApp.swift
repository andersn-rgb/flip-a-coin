import SwiftUI

@main
struct FlipACoinApp: App {
    @State private var scores = HighScoreService()
    @State private var flips = FlipStats()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(scores)
                .environment(flips)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // Check for new or changed sponsor coin faces each time the app opens.
            if phase == .active { SponsorFaces.shared.refresh() }
        }
    }
}
