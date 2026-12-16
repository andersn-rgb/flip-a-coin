import SwiftUI

/// A tab in the High scores sheet: one of the top 10 lists, or Stats.
enum HighScoreTab: Hashable {
    case board(BoardResult.Scope)
    case stats

    static let all: [HighScoreTab] = BoardResult.Scope.allCases.map(HighScoreTab.board) + [.stats]
}

/// Top 10 streaks, with one tab each for the player's zip code, country and the world, plus flip stats.
struct LeaderboardView: View {
    @Environment(HighScoreService.self) private var scores
    @Environment(FlipStats.self) private var flips
    @Environment(\.dismiss) private var dismiss
    @State private var tab: HighScoreTab = .board(.zip)
    @State private var entries: [LeaderboardEntry]?
    @State private var totals: FlipTotals?
    /// Players with the #1 streak in the most zip codes, shown on the Stats tab.
    @State private var zipLeaders: [LeaderboardEntry] = []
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

                Picker("List", selection: $tab) {
                    ForEach(HighScoreTab.all, id: \.self) { tab in
                        Text(title(for: tab)).tag(tab)
                    }
                }
                .pickerStyle(.segmented)

                content
                Spacer(minLength: 0)
            }
            .padding(20)
        }
        .preferredColorScheme(.dark)
        .task(id: tab) { await load() }
    }

    private func title(for tab: HighScoreTab) -> String {
        switch tab {
        case .board(let scope): scores.tabTitle(for: scope)
        case .stats: "Stats"
        }
    }

    @ViewBuilder
    private var content: some View {
        if tab == .stats {
            statsContent
        } else if !scores.isSignedIn {
            message("Sign in to Game Center to see the high score lists.")
        } else if tab == .board(.zip) && scores.postalCode == nil {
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

    // MARK: Stats

    @ViewBuilder
    private var statsContent: some View {
        if failed {
            message("The stats could not be loaded. Check your connection and try again.")
        } else if let totals {
            ScrollView {
                VStack(spacing: 10) {
                    Text("Flips by everyone")
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 10) {
                        statTile("Today", totals.today, totals.todaySides)
                        statTile("This year", totals.thisYear, totals.yearSides)
                        statTile("Ever", totals.ever, totals.everSides)
                    }
                    Text("“Today” follows Central European Time.")
                        .font(.system(size: 13, design: .rounded))
                        .foregroundStyle(.white.opacity(0.45))
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if !totals.topCountries.isEmpty {
                        Text("Top countries, flips ever")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 14)
                        ForEach(Array(totals.topCountries.enumerated()), id: \.offset) { index, country in
                            row(LeaderboardEntry(id: country.code, rank: index + 1,
                                                 name: countryLabel(country.code), score: country.flips,
                                                 isMe: country.code == scores.countryCode))
                        }
                    }

                    if !zipLeaders.isEmpty {
                        Text("Most zip codes at #1")
                            .font(.system(size: 15, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 14)
                        ForEach(zipLeaders) { row($0) }
                    }

                    Text("Your flips ever: \(flips.myTotal.formatted())")
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.top, 14)
                }
            }
        } else {
            ProgressView()
                .tint(.white)
                .padding(.top, 40)
        }
    }

    private func statTile(_ label: String, _ value: Int, _ sides: FlipTotals.Sides) -> some View {
        VStack(spacing: 6) {
            Text(value.formatted())
                .font(.system(size: 26, weight: .heavy, design: .rounded))
                .foregroundStyle(Palette.gold)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text(label)
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
            SidesBar(sides: sides)
                .padding(.horizontal, 10)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        entries = nil
        totals = nil
        failed = false
        do {
            switch tab {
            case .stats:
                async let leaders = try? await scores.zipLeaders()
                let loaded = try await flips.loadTotals()
                zipLeaders = await leaders ?? []
                totals = loaded
            case .board(let scope):
                guard scores.isSignedIn else { return }
                entries = try await scores.topTen(scope)
            }
        } catch {
            failed = true
        }
    }
}

/// A small bar split into heads (gold) and tails (silver), with the percentages under it.
struct SidesBar: View {
    let sides: FlipTotals.Sides

    var body: some View {
        let share = sides.headsShare
        let headsPercent = share.map { Int(($0 * 100).rounded()) }
        VStack(spacing: 3) {
            GeometryReader { proxy in
                let headsWidth = proxy.size.width * (share ?? 0.5)
                HStack(spacing: 0) {
                    segment(headsPercent, width: headsWidth, color: Palette.gold)
                    segment(headsPercent.map { 100 - $0 }, width: proxy.size.width - headsWidth,
                            color: Color(white: 0.78))
                }
                .opacity(share == nil ? 0.25 : 1)
            }
            .frame(height: 18)
            .clipShape(Capsule())
            HStack {
                Text("Heads")
                Spacer(minLength: 2)
                Text("Tails")
            }
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.5))
            .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(headsPercent.map { "Heads \($0) percent, tails \(100 - $0) percent" } ?? "No heads or tails counted yet")
    }

    /// One side of the bar, with its percentage written on it when there is room.
    private func segment(_ percent: Int?, width: CGFloat, color: Color) -> some View {
        ZStack {
            Rectangle().fill(color)
            if let percent, width >= 26 {
                Text("\(percent)%")
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.horizontal, 2)
            }
        }
        .frame(width: max(width, 0))
    }
}
