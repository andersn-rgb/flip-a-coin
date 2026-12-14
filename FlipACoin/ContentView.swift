import SwiftUI
import GameKit

enum AppMode: String {
    case menu, decide, guess
}

/// Root of the app: the start screen, then Decide or Guess.
struct ContentView: View {
    @Environment(HighScoreService.self) private var scores
    /// The last mode played. Later launches skip the start screen and open it directly.
    @AppStorage("lastMode") private var lastMode = AppMode.menu.rawValue
    @State private var mode: AppMode = .menu

    var body: some View {
        ZStack {
            AppBackground()
            switch mode {
            case .menu:
                MenuView { mode = $0 }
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
        .onChange(of: mode, initial: true) {
            if mode != .menu { lastMode = mode.rawValue }
            updateAccessPoint()
        }
        .onChange(of: scores.isSignedIn) { updateAccessPoint() }
    }

    /// Shows the Game Center button (to browse the leaderboard) on the start screen only.
    private func updateAccessPoint() {
        GKAccessPoint.shared.location = .topTrailing
        GKAccessPoint.shared.isActive = mode == .menu && scores.isSignedIn
    }
}

struct MenuView: View {
    var onSelect: (AppMode) -> Void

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
            Spacer().frame(height: 32)
        }
        .padding(.horizontal, 24)
    }
}

#Preview {
    ContentView()
        .environment(HighScoreService())
}
