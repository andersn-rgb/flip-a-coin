import SwiftUI

enum AppMode: String {
    case menu, decide, guess
}

/// Root of the app: the start screen, then Decide or Guess.
struct ContentView: View {
    @Environment(HighScoreService.self) private var scores
    @Environment(FlipStats.self) private var flips
    @Environment(AdManager.self) private var ads
    /// Every fresh launch starts on the start screen. Coming back from the background keeps the current mode.
    @State private var mode: AppMode = .menu
    @State private var showLeaderboard = false

    var body: some View {
        ZStack {
            AppBackground()
            switch mode {
            case .menu:
                MenuView(onSelect: { mode = $0 }, onLeaderboard: { showLeaderboard = true },
                         onPrivacy: ads.privacyOptionsRequired ? { ads.showPrivacyOptions() } : nil)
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
            scores.signIn()
            // Upload any flips that could not be uploaded last time.
            Task { await flips.sync() }
            // Consent form and tracking question (first launch), then load the first ad.
            Task { await ads.start() }
        }
        .sheet(isPresented: $showLeaderboard) { LeaderboardView().environment(scores).environment(flips) }
    }
}

struct MenuView: View {
    var onSelect: (AppMode) -> Void
    var onLeaderboard: () -> Void
    /// Shown only where the law requires a way to change ad consent (EEA, UK).
    var onPrivacy: (() -> Void)?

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
            if let onPrivacy {
                Button("Privacy choices", action: onPrivacy)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer().frame(height: 16)
        }
        .padding(.horizontal, 24)
    }
}

#Preview {
    ContentView()
        .environment(HighScoreService())
        .environment(FlipStats())
        .environment(AdManager())
}
