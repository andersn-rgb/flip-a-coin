import SwiftUI

/// Decide mode: exactly version 1.0. Tap anywhere to flip.
struct DecideView: View {
    var onMenu: () -> Void

    @Environment(FlipStats.self) private var flips
    @Environment(AdManager.self) private var ads

    @State private var coin = CoinAnimator()
    @State private var resultText = "Tap to flip"
    @State private var landings = 0

    var body: some View {
        ZStack {
            AppBackground()

            VStack(spacing: 56) {
                Spacer()
                CoinView(angle: coin.angle)
                    .frame(width: 230, height: 230)
                    .offset(y: coin.lift)
                Text(resultText)
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .opacity(coin.isFlipping ? 0 : 1)
                    .animation(.easeInOut(duration: 0.2), value: coin.isFlipping)
                Spacer()
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: flip)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(resultText)
            .accessibilityHint("Double tap to flip the coin")
            .accessibilityAddTraits(.isButton)

            VStack {
                HStack {
                    MenuButton(action: onMenu)
                    Spacer()
                }
                Spacer()
            }
            .padding(.horizontal, 12)
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: landings)
    }

    private func flip() {
        coin.flip { landedHeads in
            resultText = landedHeads ? "Heads" : "Tails"
            landings += 1
            flips.recordFlip(heads: landedHeads)
            ads.flipLanded()
        }
    }
}
