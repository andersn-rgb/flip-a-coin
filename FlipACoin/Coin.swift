import SwiftUI
import Observation

/// Owns the coin's flip animation so both Decide and Guess flip it the same way.
@MainActor
@Observable
final class CoinAnimator {
    /// Rotation of the coin in degrees. At rest it is always a multiple of 180:
    /// even multiples show heads, odd multiples show tails.
    var angle: Double = 0
    /// Vertical offset used to toss the coin up and let it fall back down.
    var lift: CGFloat = 0
    private(set) var isFlipping = false

    let duration = 1.4

    /// Flips the coin to a random side and calls `done` with true for heads once it has landed.
    func flip(_ done: @escaping @MainActor (Bool) -> Void) {
        guard !isFlipping else { return }
        isFlipping = true

        let landsOnHeads = Bool.random()
        let showingHeads = Int((angle / 180).rounded()) % 2 == 0

        // Five full turns, plus one extra half turn if the coin must change side.
        var halfTurns = 10
        if landsOnHeads != showingHeads { halfTurns += 1 }

        withAnimation(.easeOut(duration: duration)) {
            angle += Double(halfTurns) * 180
        }
        withAnimation(.easeOut(duration: duration / 2)) {
            lift = -200
        } completion: {
            withAnimation(.easeIn(duration: self.duration / 2)) {
                self.lift = 0
            } completion: {
                self.isFlipping = false
                done(landsOnHeads)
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

    /// Sponsor artwork from CloudKit, if a sponsor is running in the player's country.
    private var sponsors: SponsorFaces { .shared }

    private let gold = LinearGradient(
        colors: [Color(red: 1.00, green: 0.87, blue: 0.45),
                 Color(red: 0.85, green: 0.62, blue: 0.16),
                 Color(red: 0.98, green: 0.80, blue: 0.35)],
        startPoint: .topLeading, endPoint: .bottomTrailing
    )
    private let engraving = Color(red: 0.55, green: 0.36, blue: 0.05)

    var body: some View {
        let sponsorImage = sponsors.image(heads: isHeads)
        let fill = sponsors.current?.fill ?? false
        GeometryReader { geo in
            let size = min(geo.size.width, geo.size.height)
            ZStack {
                Circle().fill(gold)
                if let sponsorImage, fill {
                    // Round artwork covering the whole face inside the gold rim.
                    Image(uiImage: sponsorImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size * 0.86, height: size * 0.86)
                        .clipShape(Circle())
                }
                Circle()
                    .strokeBorder(engraving.opacity(0.6), lineWidth: size * 0.03)
                    .padding(size * 0.07)
                if let sponsorImage, !fill {
                    // A logo on the gold coin, with the side named below it.
                    VStack(spacing: size * 0.03) {
                        Image(uiImage: sponsorImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: size * 0.5, height: size * 0.4)
                        label(size: size * 0.09)
                    }
                } else if sponsorImage == nil {
                    VStack(spacing: size * 0.03) {
                        Image(systemName: isHeads ? "crown.fill" : "star.fill")
                            .font(.system(size: size * 0.3))
                        label(size: size * 0.11)
                    }
                    .foregroundStyle(engraving)
                }
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText(sponsored: sponsorImage != nil))
    }

    private func label(size: CGFloat) -> some View {
        Text(isHeads ? "HEADS" : "TAILS")
            .font(.system(size: size, weight: .heavy, design: .serif))
            .tracking(2)
            .foregroundStyle(engraving)
    }

    private func accessibilityText(sponsored: Bool) -> String {
        let side = isHeads ? "Heads" : "Tails"
        guard sponsored, let name = sponsors.current?.name, !name.isEmpty else { return side }
        return "\(side), \(name)"
    }
}
