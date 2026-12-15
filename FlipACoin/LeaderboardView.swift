import SwiftUI

/// Top 10 streaks, with one tab each for the player's zip code, country and the world.
struct LeaderboardView: View {
    @Environment(HighScoreService.self) private var scores
    @Environment(\.dismiss) private var dismiss
    @State private var scope: BoardResult.Scope = .zip
    @State private var entries: [LeaderboardEntry]?
    @State private var failed = false

    var body: some View {
        ZStack {
            AppBackground()

            VStack(spacing: 18) {
                HStack {
                    Text("High scores")
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 28))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .accessibilityLabel("Close")
                }

                Picker("List", selection: $scope) {
                    ForEach(BoardResult.Scope.allCases, id: \.self) { scope in
                        Text(scores.tabTitle(for: scope)).tag(scope)
                    }
                }
                .pickerStyle(.segmented)

                content
                Spacer(minLength: 0)
            }
            .padding(20)
        }
        .preferredColorScheme(.dark)
        .task(id: scope) { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if !scores.isSignedIn {
            message("Sign in to Game Center to see the high score lists.")
        } else if scope == .zip && scores.postalCode == nil {
            message("Allow location access for Flip a Coin in Settings to see the list for your zip code.")
        } else if failed {
            message("The list could not be loaded. Check your connection and try again.")
        } else if let entries {
            if entries.isEmpty {
                message("No scores yet. Be the first!")
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(entries) { row($0) }
                    }
                }
            }
        } else {
            ProgressView()
                .tint(.white)
                .padding(.top, 40)
        }
    }

    private func row(_ entry: LeaderboardEntry) -> some View {
        HStack(spacing: 14) {
            Text("\(entry.rank)")
                .font(.system(size: 20, weight: .heavy, design: .rounded))
                .foregroundStyle(entry.rank <= 3 ? Palette.gold : .white.opacity(0.6))
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.isMe ? "\(entry.name) (you)" : entry.name)
                    .font(.system(size: 18, weight: entry.isMe ? .bold : .medium, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let detail = entry.detail {
                    Text(detail)
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text("\(entry.score)")
                .font(.system(size: 20, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.gold)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.white.opacity(entry.isMe ? 0.16 : 0.06),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(Palette.gold.opacity(entry.isMe ? 0.8 : 0), lineWidth: 1.5))
        .accessibilityElement(children: .combine)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 17, design: .rounded))
            .foregroundStyle(.white.opacity(0.7))
            .multilineTextAlignment(.center)
            .padding(.top, 40)
    }

    private func load() async {
        entries = nil
        failed = false
        guard scores.isSignedIn else { return }
        do {
            entries = try await scores.topTen(scope)
        } catch {
            failed = true
        }
    }
}
