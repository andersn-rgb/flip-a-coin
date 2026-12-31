import SwiftUI
import Observation
import AppTrackingTransparency
import GoogleMobileAds
import UserMessagingPlatform

/// A short full-screen ad after every 100 flips (Decide and Guess together).
///
/// Only family-friendly ads: the maximum ad content rating is G ("general audiences"), so Google
/// never serves ads rated PG, T or MA in this app. Consent comes first: Google's consent form
/// (GDPR, shown in Norway, the EEA, the UK and Switzerland) and then Apple's tracking question.
/// Players who say no still see ads, just not personalised ones.
@MainActor
@Observable
final class AdManager {
    /// Flips between two ads.
    static let flipsPerAd = 100

    /// The "Every 100 flips" interstitial ad unit in AdMob. Debug builds use Google's test ad unit,
    /// so running the app from Xcode never shows (or counts clicks on) real ads.
    #if DEBUG
    static let interstitialUnitID = "ca-app-pub-3940256099942544/4411468910"
    #else
    static let interstitialUnitID = "ca-app-pub-7913853762970171/6113536955"
    #endif

    private enum Key {
        static let flipsSinceAd = "adFlipsSinceLastAd"
    }

    /// True when the player must be able to change their consent (EEA and UK): the start screen then
    /// shows a "Privacy choices" button.
    private(set) var privacyOptionsRequired = false

    @ObservationIgnored private var interstitial: InterstitialAd?
    @ObservationIgnored private var isLoading = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private let delegate = AdDelegate()
    private let defaults = UserDefaults.standard

    private var flipsSinceAd: Int {
        get { defaults.integer(forKey: Key.flipsSinceAd) }
        set { defaults.set(newValue, forKey: Key.flipsSinceAd) }
    }

    init() {
        delegate.onDismiss = { [weak self] in
            self?.interstitial = nil
            Task { await self?.loadAd() }
        }
    }

    /// Asks for consent if needed, then starts the ads SDK and loads the first ad. Call once at launch.
    func start() async {
        guard !started else { return }
        started = true

        // Child-safe content: G-rated ads only. Must be set before the SDK starts.
        MobileAds.shared.requestConfiguration.maxAdContentRating = GADMaxAdContentRating.general

        await gatherConsent()
        guard ConsentInformation.shared.canRequestAds else { return }

        await MobileAds.shared.start()
        await loadAd()
    }

    /// Call after every coin landing. After 100 flips the next ready ad is shown, a moment after the
    /// coin lands so the player sees the result first.
    func flipLanded() {
        flipsSinceAd += 1
        guard flipsSinceAd >= Self.flipsPerAd else { return }
        guard let ad = interstitial else {
            // No ad ready (offline, no consent, nothing to show): try on a later flip.
            Task { await loadAd() }
            return
        }
        flipsSinceAd = 0
        interstitial = nil
        Task {
            try? await Task.sleep(for: .seconds(1))
            ad.present(from: nil)
        }
    }

    /// Opens Google's form so the player can change their consent.
    func showPrivacyOptions() {
        Task {
            try? await ConsentForm.presentPrivacyOptionsForm(from: nil)
            updatePrivacyOptions()
        }
    }

    // MARK: Private

    private func gatherConsent() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            ConsentInformation.shared.requestConsentInfoUpdate(with: RequestParameters()) { _ in
                done.resume()
            }
        }
        try? await ConsentForm.loadAndPresentIfRequired(from: nil)
        updatePrivacyOptions()

        // Apple's tracking question. If Google's consent form already asked it (its IDFA message),
        // the status is no longer notDetermined and nothing is shown twice.
        if ATTrackingManager.trackingAuthorizationStatus == .notDetermined {
            // The prompt only shows while the app is active; give the consent form time to close.
            try? await Task.sleep(for: .seconds(0.5))
            _ = await ATTrackingManager.requestTrackingAuthorization()
        }
    }

    private func updatePrivacyOptions() {
        privacyOptionsRequired = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
    }

    private func loadAd() async {
        guard started, interstitial == nil, !isLoading, ConsentInformation.shared.canRequestAds else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let ad = try await InterstitialAd.load(with: Self.interstitialUnitID, request: Request())
            ad.fullScreenContentDelegate = delegate
            interstitial = ad
        } catch {
            interstitial = nil
        }
    }
}

/// Gets told when the ad closes, so the next one can load.
private final class AdDelegate: NSObject, FullScreenContentDelegate {
    var onDismiss: (@MainActor () -> Void)?

    func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        Task { @MainActor in onDismiss?() }
    }

    func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        Task { @MainActor in onDismiss?() }
    }
}
