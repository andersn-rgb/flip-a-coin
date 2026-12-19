import SwiftUI

/// What the Game Over card shows for one finished game.
struct GameOverInfo: Identifiable {
    let id = UUID()
    let streak: Int
    let best: Int
    let isNewPersonalBest: Bool
    let landed: String
    /// nil while the high score lists are loading.
    var results: [BoardResult]?
}

/// Guess mode: pick Heads or Tails, keep guessing right to build a streak.
struct GuessView: View {
    var onMenu: () -> Void

    @Environment(HighScoreService.self) private var scores
    @Environment(FlipStats.self) private var flips
    @Environment(AdManager.self) private var ads
    @State private var coin = CoinAnimator()
    @State private var streak = 0
    @State private var message = "Heads or tails?"
    @State private var gameOver: GameOverInfo?
    @State private var milestone: Milestone?
    @State private var showLeaderboard = false
    @State private var correctGuesses = 0
    @State private var misses = 0

    var body: some View {
        ZStack {
            AppBackground()

            VStack(spacing: 0) {
                HStack {
                    MenuButton(action: onMenu)
                    Spacer()
                }
                .frame(height: 48)
                .padding(.horizontal, 12)

                Spacer()
                CoinView(angle: coin.angle)
                    .frame(width: 210, height: 210)
                    .offset(y: coin.lift)
                Text(message)
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .opacity(coin.isFlipping ? 0 : 1)
                    .animation(.easeInOut(duration: 0.2), value: coin.isFlipping)
                    .padding(.top, 48)
                    .accessibilityAddTraits(.updatesFrequently)
                // Streak counter sits under the message, clear of the Dynamic Island.
                ZStack {
                    if streak > 0 {
                        StreakBadge(streak: streak)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(height: 44)
                .padding(.top, 16)
                Spacer()

                HStack(spacing: 16) {
                    GuessButton(title: "Heads", symbol: "crown.fill") { guess(heads: true) }
                    GuessButton(title: "Tails", symbol: "star.fill") { guess(heads: false) }
                }
                .disabled(coin.isFlipping || gameOver != nil || milestone != nil)
                .opacity(coin.isFlipping ? 0.6 : 1)
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }

            if let milestone {
                MilestoneView(milestone: milestone) {
                    withAnimation(.spring(duration: 0.35)) { self.milestone = nil }
                }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            }

            if let gameOver {
                GameOverView(info: gameOver,
                             isSignedIn: scores.isSignedIn,
                             onRetry: retry,
                             onMenu: onMenu,
                             onLeaderboard: { showLeaderboard = true })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .sensoryFeedback(.success, trigger: correctGuesses)
        .sensoryFeedback(.error, trigger: misses)
        .sensoryFeedback(.success, trigger: milestone?.streak) { _, new in new != nil }
        .onAppear { scores.lookUpPostalCodeIfNeeded() }
        .sheet(isPresented: $showLeaderboard) { LeaderboardView().environment(scores).environment(flips) }
    }

    private func guess(heads: Bool) {
        coin.flip { landedHeads in
            flips.recordFlip(heads: landedHeads)
            ads.flipLanded()
            let side = landedHeads ? "Heads" : "Tails"
            if landedHeads == heads {
                correctGuesses += 1
                message = "\(side)! Correct"
                withAnimation(.spring(duration: 0.35, bounce: 0.5)) { streak += 1 }
                if let reached = Milestone.reached(streak) {
                    withAnimation(.spring(duration: 0.45)) { milestone = reached }
                }
            } else {
                misses += 1
                message = side
                endGame(landed: side)
            }
        }
    }

    private func endGame(landed: String) {
        let finalStreak = streak
        let info = GameOverInfo(streak: finalStreak,
                                best: max(scores.personalBest, finalStreak),
                                isNewPersonalBest: finalStreak > scores.personalBest,
                                landed: landed,
                                results: scores.isSignedIn ? nil : [])
        withAnimation(.spring(duration: 0.45)) { gameOver = info }

        Task {
            let results = await scores.finishGame(streak: finalStreak)
            // Ignore late answers if the player already pressed Retry.
            if gameOver?.id == info.id {
                withAnimation { gameOver?.results = results }
            }
        }
    }

    private func retry() {
        withAnimation(.spring(duration: 0.4)) {
            gameOver = nil
            streak = 0
        }
        message = "Heads or tails?"
    }
}

struct GameOverView: View {
    let info: GameOverInfo
    let isSignedIn: Bool
    let onRetry: () -> Void
    let onMenu: () -> Void
    let onLeaderboard: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()

            VStack(spacing: 18) {
                Text("Game Over")
                    .font(.system(size: 42, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                Text("It landed on \(info.landed)")
                    .font(.system(size: 17, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))

                HStack(spacing: 40) {
                    stat("Streak", info.streak)
                    stat("Your best", info.best)
                }
                if info.isNewPersonalBest && info.streak > 0 {
                    Text("New personal best!")
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(Palette.gold)
                }

                boards
                    .padding(.vertical, 4)

                if isSignedIn {
                    Button(action: onLeaderboard) {
                        Label("See top 10", systemImage: "trophy.fill")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundStyle(Palette.gold)
                    }
                }

                Button(action: onRetry) {
                    Text("Retry")
                        .font(.system(size: 24, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Palette.gold, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .buttonStyle(PressScaleStyle())

                Button("Menu", action: onMenu)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(28)
            .background(Color(red: 0.08, green: 0.09, blue: 0.16),
                        in: RoundedRectangle(cornerRadius: 32, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous)
                .strokeBorder(Palette.gold.opacity(0.35), lineWidth: 1))
            .padding(.horizontal, 20)
        }
    }

    @ViewBuilder
    private var boards: some View {
        if !isSignedIn {
            Text("Sign in to Game Center to join the high score lists.")
                .font(.system(size: 15, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
        } else if let results = info.results {
            if results.isEmpty {
                Text("High score lists are not available right now.")
                    .font(.system(size: 15, design: .rounded))
                    .foregroundStyle(.white.opacity(0.7))
            } else {
                VStack(spacing: 10) {
                    ForEach(results) { BoardRow(result: $0) }
                }
            }
        } else {
            ProgressView()
                .tint(.white)
                .frame(height: 60)
        }
    }

    private func stat(_ title: String, _ value: Int) -> some View {
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.system(size: 40, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.gold)
            Text(title)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
        }
    }
}

struct BoardRow: View {
    let result: BoardResult

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: result.scope.symbol)
                .frame(width: 22)
                .foregroundStyle(Palette.gold)
            Text(result.title)
                .foregroundStyle(.white)
                .lineLimit(1)
            Spacer(minLength: 8)
            if result.madeIt {
                Text("New high score!")
                    .fontWeight(.bold)
                    .foregroundStyle(Palette.gold)
            } else if let score = result.recordScore {
                Text(recordText(score))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            } else {
                Text("Be the first!")
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .font(.system(size: 16, weight: .medium, design: .rounded))
    }

    private func recordText(_ score: Int) -> String {
        if let holder = result.recordHolder, !holder.isEmpty {
            return "Record \(score) · \(holder)"
        }
        return "Record \(score)"
    }
}
