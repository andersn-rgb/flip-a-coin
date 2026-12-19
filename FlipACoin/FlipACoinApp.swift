import SwiftUI

@main
struct FlipACoinApp: App {
    @State private var scores = HighScoreService()
    @State private var flips = FlipStats()
    @State private var ads = AdManager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(scores)
                .environment(flips)
                .environment(ads)
        }
    }
}
