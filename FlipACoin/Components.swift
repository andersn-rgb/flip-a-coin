import SwiftUI

enum Palette {
    static let gold = Color(red: 0.98, green: 0.80, blue: 0.35)
    static let deepGold = Color(red: 0.85, green: 0.62, blue: 0.16)
    static let ink = Color(red: 0.25, green: 0.16, blue: 0.02)
}

struct AppBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Color(red: 0.11, green: 0.13, blue: 0.22),
                     Color(red: 0.03, green: 0.04, blue: 0.09)],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

/// Large button on the start screen.
struct ModeButton: View {
    let title: String
    let subtitle: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: symbol)
                    .font(.system(size: 30, weight: .semibold))
                    .frame(width: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 26, weight: .heavy, design: .rounded))
                    Text(subtitle)
                        .font(.system(size: 15, weight: .medium, design: .rounded))
                        .opacity(0.75)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 18, weight: .bold))
                    .opacity(0.6)
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 22)
            .padding(.vertical, 18)
            .background(
                LinearGradient(colors: [Palette.gold, Palette.deepGold],
                               startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
        }
        .buttonStyle(PressScaleStyle())
    }
}

/// Small "back to start screen" button in the top left corner.
struct MenuButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Back to start")
    }
}

/// Heads or Tails button at the bottom of Guess mode.
struct GuessButton: View {
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 26, weight: .semibold))
                Text(title)
                    .font(.system(size: 22, weight: .heavy, design: .rounded))
            }
            .foregroundStyle(Palette.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
            .background(Palette.gold, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
    }
}

/// The streak count in the top right corner.
struct StreakBadge: View {
    let streak: Int

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "flame.fill")
            Text("\(streak)")
                .contentTransition(.numericText(value: Double(streak)))
        }
        .font(.system(size: 20, weight: .heavy, design: .rounded))
        .foregroundStyle(Palette.ink)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Palette.gold, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Streak \(streak)")
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
