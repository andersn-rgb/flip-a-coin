import SwiftUI

/// Messages shown in Guess mode when a streak reaches a milestone.
/// To change a text, edit it here. The secret message is `secretMessage` below.
struct Milestone: Identifiable {
    let streak: Int
    let title: String
    let message: String
    let isSecret: Bool

    var id: Int { streak }

    /// The secret shown at 25 in a row. Placeholder until the real message is decided.
    static let secretMessage = "Congratulations, you are great at guessing coin flips."

    static let all: [Milestone] = [
        Milestone(streak: 3, // TEST BUILD ONLY: real value 10
                  title: "10 in a row!",
                  message: "The chance of that is 1 in 1,024.",
                  isSecret: false),
        Milestone(streak: 4, // TEST BUILD ONLY: real value 20
                  title: "20 in a row!",
                  message: "The chance of that is 1 in 1,048,576, about one in a million.\nAlmost at the secret reveal…",
                  isSecret: false),
        Milestone(streak: 5, // TEST BUILD ONLY: real value 25
                  title: "25 in a row!",
                  message: "The chance of that is 1 in 33,554,432.\n\n" + secretMessage,
                  isSecret: true),
    ]

    static func reached(_ streak: Int) -> Milestone? {
        all.first { $0.streak == streak }
    }
}

/// Card shown over the coin when a milestone is reached. The game continues after "Keep going".
struct MilestoneView: View {
    let milestone: Milestone
    let onContinue: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea()

            VStack(spacing: 18) {
                Image(systemName: milestone.isSecret ? "sparkles" : "flame.fill")
                    .font(.system(size: 44, weight: .bold))
                    .foregroundStyle(Palette.gold)
                Text(milestone.title)
                    .font(.system(size: 36, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                if milestone.isSecret {
                    Text("Secret unlocked")
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .textCase(.uppercase)
                        .tracking(2)
                        .foregroundStyle(Palette.gold)
                }
                Text(milestone.message)
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Button(action: onContinue) {
                    Text("Keep going")
                        .font(.system(size: 22, weight: .heavy, design: .rounded))
                        .foregroundStyle(Palette.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Palette.gold, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
                .buttonStyle(PressScaleStyle())
                .padding(.top, 6)
            }
            .padding(28)
            .background(Color(red: 0.08, green: 0.09, blue: 0.16),
                        in: RoundedRectangle(cornerRadius: 32, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous)
                .strokeBorder(Palette.gold.opacity(milestone.isSecret ? 0.9 : 0.35), lineWidth: milestone.isSecret ? 2 : 1))
            .padding(.horizontal, 20)
        }
    }
}
