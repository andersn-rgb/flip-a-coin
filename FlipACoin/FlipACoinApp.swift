import SwiftUI

@main
struct FlipACoinApp: App {
    @State private var scores = HighScoreService()
    @State private var flips = FlipStats()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(scores)
                .environment(flips)
        }
    }
}
