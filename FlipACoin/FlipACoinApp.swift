import SwiftUI

@main
struct FlipACoinApp: App {
    @State private var scores = HighScoreService()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(scores)
        }
    }
}
