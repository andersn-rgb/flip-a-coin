import SwiftUI

enum AppMode: String {
    case menu, decide, guess
}

/// Root of the app: the start screen, then Decide or Guess.
struct ContentView: View {
    @Environment(HighScoreService.self) private var scores
    /// The last mode played. Later launches skip the start screen and open it directly.
    @AppStorage("lastMode") private var lastMode = AppMode.menu.rawValue
    @State private var mode: AppMode = .menu
    @State private var showLeaderboard = false

    var body: some View {
        ZStack {
            AppBackground()
            switch mode {
            case .menu:
                MenuView(onSelect: { mode = $0 }, onLeaderboard: { showLeaderboard = true })
                    .transition(.opacity)
            case .decide:
                DecideView { mode = .menu }
                    .transition(.move(edge: .trailing))
            case .guess:
                GuessView { mode = .menu }
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: mode)
        .onAppear {
            // Open the last mode straight away, without the slide-in animation.
            var noAnimation = Transaction()
            noAnimation.disablesAnimations = true
            withTransaction(noAnimation) { mode = AppMode(rawValue: lastMode) ?? .menu }
            scores.signIn()
        }
        .onChange(of: mode) {
            if mode != .menu { lastMode = mode.rawValue }
        }
        .sheet(isPresented: $showLeaderboard) { LeaderboardView().environment(scores) }
    }
}

struct MenuView: View {
    var onSelect: (AppMode) -> Void
    var onLeaderboard: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            CoinFace(isHeads: true)
                .frame(width: 150, height: 150)
                .shadow(color: .black.opacity(0.5), radius: 16, y: 10)
            Text("Flip a Coin")
                .font(.system(size: 40, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .padding(.top, 12)
            Spacer()
            ModeButton(title: "Decide", subtitle: "Tap the screen to flip", symbol: "hand.tap.fill") {
                onSelect(.decide)
            }
            ModeButton(title: "Guess", subtitle: "Call it and build a streak", symbol: "questionmark.circle.fill") {
                onSelect(.guess)
            }
            Button(action: onLeaderboard) {
                Label("High scores", systemImage: "trophy.fill")
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.gold)
                    .padding(.vertical, 10)
            }
            Spacer().frame(height: 16)
        }
        .padding(.horizontal, 24)
    }
}

#Preview {
    ContentView()
        .environment(HighScoreService())
}
