import SwiftUI

struct ContentView: View {
    /// Rotation of the coin in degrees. At rest it is always a multiple of 180:
    /// even multiples show heads, odd multiples show tails.
    @State private var angle: Double = 0
    /// Vertical offset used to toss the coin up and let it fall back down.
    @State private var lift: CGFloat = 0
    @State private var isFlipping = false
    @State private var resultText = "Tap to flip"
    @State private var landings = 0

    private let flipDuration = 1.4

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.11, green: 0.13, blue: 0.22),
                         Color(red: 0.03, green: 0.04, blue: 0.09)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 56) {
                Spacer()
                CoinView(angle: angle)
                    .frame(width: 230, height: 230)
                    .offset(y: lift)
                Text(resultText)
                    .font(.system(size: 36, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .opacity(isFlipping ? 0 : 1)
                    .animation(.easeInOut(duration: 0.2), value: isFlipping)
                Spacer()
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: flip)
        .sensoryFeedback(.impact(weight: .medium), trigger: landings)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(resultText)
        .accessibilityHint("Double tap to flip the coin")
        .accessibilityAddTraits(.isButton)
    }

    private func flip() {
        guard !isFlipping else { return }
        isFlipping = true

        let landsOnHeads = Bool.random()
        let showingHeads = Int((angle / 180).rounded()) % 2 == 0

        // Five full turns, plus one extra half turn if the coin must change side.
        var halfTurns = 10
        if landsOnHeads != showingHeads { halfTurns += 1 }

        withAnimation(.easeOut(duration: flipDuration)) {
            angle += Double(halfTurns) * 180
        }
        withAnimation(.easeOut(duration: flipDuration / 2)) {
            lift = -200
        } completion: {
            withAnimation(.easeIn(duration: flipDuration / 2)) {
                lift = 0
            } completion: {
                resultText = landsOnHeads ? "Heads" : "Tails"
                landings += 1
                isFlipping = false
            }
        }
    }
}

/// Draws the coin, showing the face that points towards the viewer for the current angle.
struct CoinView: View, Animatable {
    var angle: Double

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    var body: some View {
        let showingHeads = cos(angle * .pi / 180) >= 0
        CoinFace(isHeads: showingHeads)
            // The back face is seen upside down after half a turn; un-flip it.
            .scaleEffect(x: 1, y: showingHeads ? 1 : -1)
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0), perspective: 0.4)
            .shadow(color: .black.opacity(0.5), radius: 16, y: 10)
    }
}

struct CoinFace: View {
    let isHeads: Bool

    private let gold = LinearGradient(
        colors: [Color(red: 1.00, green: 0.87, blue: 0.45),
                 Color(red: 0.85, green: 0.62, blue: 0.16),
                 Color(red: 0.98, green: 0.80, blue: 0.35)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    private let engraving = Color(red: 0.55, green: 0.36, blue: 0.05)

    var body: some View {
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                Circle().fill(gold)
                Circle()
                    .strokeBorder(engraving.opacity(0.6), lineWidth: size * 0.03)
                    .padding(size * 0.07)
                VStack(spacing: size * 0.03) {
                    Image(systemName: isHeads ? "crown.fill" : "star.fill")
                        .font(.system(size: size * 0.3))
                    Text(isHeads ? "HEADS" : "TAILS")
                        .font(.system(size: size * 0.11, weight: .heavy, design: .serif))
                        .tracking(2)
                }
                .foregroundStyle(engraving)
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

#Preview {
    ContentView()
}
