import Foundation
import Observation
import UIKit
import GameKit
import CloudKit
import CoreLocation

/// One row on the Game Over card: how this game compares with one high score list.
struct BoardResult: Identifiable {
    enum Scope: String, CaseIterable {
        case zip, country, global

        var symbol: String {
            switch self {
            case .zip: "mappin.and.ellipse"
            case .country: "flag.fill"
            case .global: "globe.europe.africa.fill"
            }
        }
    }

    let scope: Scope
    /// "0150", "Norway" or "Global".
    let title: String
    /// The best streak on the list before this game, if anyone has played.
    let recordScore: Int?
    let recordHolder: String?
    /// True when this game's streak equals or beats the list's best.
    let madeIt: Bool

    var id: String { scope.rawValue }
}

/// One row in a top 10 list.
struct LeaderboardEntry: Identifiable {
    let id: String
    let rank: Int
    let name: String
    let score: Int
    let isMe: Bool
    /// Where the player is from: their country on the global list, their zip code on the country list.
    var detail: String? = nil
}

/// Turns a country code such as "NO" into a flag and name, such as "🇳🇴 Norway".
func countryLabel(_ code: String) -> String {
    let flag = code.uppercased().unicodeScalars
        .compactMap { UnicodeScalar(127_397 + $0.value) }
        .map(String.init)
        .joined()
    let name = Locale.current.localizedString(forRegionCode: code) ?? code
    return "\(flag) \(name)"
}

/// High scores for Guess mode.
///
/// - The player's identity (nickname) comes from Game Center, which signs in with their Apple Account.
/// - Global list: the Game Center leaderboard `best_streak`.
/// - Country and zip code lists: one `Streak` record per player in the CloudKit public database,
///   because Game Center can only rank globally and among friends.
@MainActor
@Observable
final class HighScoreService {
    static let leaderboardID = "best_streak"
    private static let bestKey = "bestStreak"
    private static let syncedKey = "cloudSyncedBest"
    private static let bestZipKey = "bestStreakZip"
    private static let bestPlaceKey = "bestStreakPlace"

    private(set) var isSignedIn = false
    private(set) var personalBest = UserDefaults.standard.integer(forKey: HighScoreService.bestKey)
    /// Two-letter country code from the iPhone's region setting, such as "NO".
    private(set) var countryCode = Locale.current.region?.identifier
    /// Postal code and the country it belongs to, found once from the player's location.
    private(set) var postalCode: String?
    /// Name of the place for the postal code, such as "Oslo".
    private(set) var placeName: String?

    private(set) var postalCountry: String?

    /// Zip code ("NO-0150") and place name where the personal best was made. The best streak stays on
    /// that zip code's list even after the player moves.
    @ObservationIgnored private var bestZip = UserDefaults.standard.string(forKey: HighScoreService.bestZipKey)
    @ObservationIgnored private var bestPlace = UserDefaults.standard.string(forKey: HighScoreService.bestPlaceKey)

    private func rememberBestLocation(zip: String?, place: String?) {
        bestZip = zip
        bestPlace = place
        UserDefaults.standard.set(zip, forKey: Self.bestZipKey)
        UserDefaults.standard.set(place, forKey: Self.bestPlaceKey)
    }

    @ObservationIgnored private let locator = PostalCodeLocator()
    @ObservationIgnored private var lookedUpPostalCode = false

    private var database: CKDatabase { CKContainer.default().publicCloudDatabase }

    // MARK: Game Center sign-in

    func signIn() {
        GKLocalPlayer.local.authenticateHandler = { [weak self] viewController, _ in
            Task { @MainActor in
                if let viewController {
                    Self.present(viewController)
                    return
                }
                self?.isSignedIn = GKLocalPlayer.local.isAuthenticated
                if GKLocalPlayer.local.isAuthenticated {
                    self?.lookUpPostalCodeIfNeeded()
                    Task { await self?.syncCloudBest() }
                }
            }
        }
    }

    private static func present(_ viewController: UIViewController) {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var presenter = scene?.keyWindow?.rootViewController
        while let next = presenter?.presentedViewController { presenter = next }
        presenter?.present(viewController, animated: true)
    }

    // MARK: Location

    /// Asks once for the player's location and keeps only the postal code. Only used for the zip code list,
    /// so it is skipped for players who are not signed in to Game Center.
    func lookUpPostalCodeIfNeeded() {
        guard isSignedIn, !lookedUpPostalCode else { return }
        lookedUpPostalCode = true
        Task {
            guard let place = await locator.lookUp() else { return }
            postalCode = place.postalCode
            placeName = place.locality
            postalCountry = place.isoCountryCode
            // The zip code may arrive after a best streak was already saved without it.
            await syncCloudBest()
        }
    }

    // MARK: Finishing a game

    /// Saves the streak and returns how it compares with each list. Returns an empty array if
    /// nothing could be loaded (no network, lists not set up yet).
    func finishGame(streak: Int) async -> [BoardResult] {
        let isPersonalBest = streak > personalBest
        if streak > personalBest {
            personalBest = streak
            UserDefaults.standard.set(streak, forKey: Self.bestKey)
            // A new best belongs to the zip code it was made in.
            rememberBestLocation(zip: zipKey, place: placeName)
        }
        guard isSignedIn else { return [] }

        // Load each list's current best before saving, so "New high score" means this game beat it.
        async let global = globalResult(streak: streak)
        async let country = countryResult(streak: streak)
        async let zip = zipResult(streak: streak, isPersonalBest: isPersonalBest)
        let results = [await zip, await country, await global].compactMap { $0 }

        await syncCloudBest()
        return results
    }

    private func globalResult(streak: Int) async -> BoardResult? {
        do {
            guard let board = try await GKLeaderboard.loadLeaderboards(IDs: [Self.leaderboardID]).first else {
                return nil
            }
            let (_, entries, _) = try await board.loadEntries(for: .global, timeScope: .allTime,
                                                              range: NSRange(location: 1, length: 1))
            let best = entries.first
            if streak > 0 {
                try await GKLeaderboard.submitScore(streak, context: 0, player: GKLocalPlayer.local,
                                                    leaderboardIDs: [Self.leaderboardID])
            }
            return BoardResult(scope: .global, title: "Global",
                               recordScore: best?.score, recordHolder: best?.player.displayName,
                               madeIt: streak > 0 && streak >= (best?.score ?? 0))
        } catch {
            return nil
        }
    }

    private func countryResult(streak: Int) async -> BoardResult? {
        guard let countryCode else { return nil }
        let name = Locale.current.localizedString(forRegionCode: countryCode) ?? countryCode
        let predicate = NSPredicate(format: "country == %@", countryCode)
        return await cloudResult(scope: .country, title: name, predicate: predicate, streak: streak)
    }

    private func zipResult(streak: Int, isPersonalBest: Bool) async -> BoardResult? {
        guard let key = zipKey, let postalCode else { return nil }
        let predicate = NSPredicate(format: "zip == %@", key)
        guard let result = await cloudResult(scope: .zip, title: postalCode, predicate: predicate,
                                             streak: streak) else { return nil }
        // Each player is listed once, at the zip code of their best streak. A streak that is not a
        // personal best does not move them to this zip code's list.
        guard result.madeIt, !isPersonalBest else { return result }
        return BoardResult(scope: result.scope, title: result.title, recordScore: result.recordScore,
                           recordHolder: result.recordHolder, madeIt: false)
    }

    /// "0150 Oslo" from a record's zip ("NO-0150") and place ("Oslo"). For the player's own row the place
    /// found on this phone is used if the record has none yet.
    private func zipDetail(_ record: CKRecord, isMe: Bool) -> String? {
        guard let zip = record["zip"] as? String else { return nil }
        let place = record["place"] as? String ?? (isMe ? bestPlace : nil)
        return [Self.postalCode(fromZipKey: zip), place].compactMap { $0 }.joined(separator: " ")
    }

    /// "NO-0150" becomes "0150".
    private static func postalCode(fromZipKey key: String) -> String {
        guard let dash = key.firstIndex(of: "-") else { return key }
        return String(key[key.index(after: dash)...])
    }

    /// Postal codes repeat between countries, so the zip list is keyed by both, such as "NO-0150".
    private var zipKey: String? {
        guard let postalCode, let postalCountry else { return nil }
        return "\(postalCountry)-\(postalCode)"
    }

    private func cloudResult(scope: BoardResult.Scope, title: String,
                             predicate: NSPredicate, streak: Int) async -> BoardResult? {
        let query = CKQuery(recordType: "Streak", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "score", ascending: false)]
        do {
            let (matches, _) = try await database.records(matching: query, resultsLimit: 1)
            let best = try matches.first?.1.get()
            let bestScore = best?["score"] as? Int
            return BoardResult(scope: scope, title: title,
                               recordScore: bestScore, recordHolder: best?["nickname"] as? String,
                               madeIt: streak > 0 && streak >= (bestScore ?? 0))
        } catch {
            return nil
        }
    }

    // MARK: Top 10 lists

    /// Tab title for a list: the zip code, the country name, or "Global".
    func tabTitle(for scope: BoardResult.Scope) -> String {
        switch scope {
        case .zip:
            return postalCode ?? "Zip code"
        case .country:
            return countryCode.flatMap { Locale.current.localizedString(forRegionCode: $0) } ?? "Country"
        case .global:
            return "Global"
        }
    }

    /// The 10 best streaks on a list. Throws when the list cannot be loaded.
    func topTen(_ scope: BoardResult.Scope) async throws -> [LeaderboardEntry] {
        switch scope {
        case .global:
            guard let board = try await GKLeaderboard.loadLeaderboards(IDs: [Self.leaderboardID]).first else {
                return []
            }
            let (_, entries, _) = try await board.loadEntries(for: .global, timeScope: .allTime,
                                                              range: NSRange(location: 1, length: 10))
            let me = GKLocalPlayer.local.teamPlayerID
            let playerCountries = await countries(of: entries.map { $0.player.teamPlayerID })
            return entries.map { entry in
                LeaderboardEntry(id: entry.player.teamPlayerID, rank: entry.rank,
                                 name: entry.player.displayName, score: entry.score,
                                 isMe: entry.player.teamPlayerID == me,
                                 detail: playerCountries[entry.player.teamPlayerID].map(countryLabel))
            }
        case .country:
            guard let countryCode else { return [] }
            return try await cloudTopTen(NSPredicate(format: "country == %@", countryCode), showZip: true)
        case .zip:
            guard let zipKey else { return [] }
            return try await cloudTopTen(NSPredicate(format: "zip == %@", zipKey), showZip: false)
        }
    }

    /// Country codes for Game Center players, read from their CloudKit records. Players without one are left out.
    private func countries(of playerIDs: [String]) async -> [String: String] {
        let ids = playerIDs.map { CKRecord.ID(recordName: "player-\($0)") }
        guard !ids.isEmpty, let results = try? await database.records(for: ids, desiredKeys: ["country"]) else {
            return [:]
        }
        var countries: [String: String] = [:]
        for playerID in playerIDs {
            let id = CKRecord.ID(recordName: "player-\(playerID)")
            if let record = try? results[id]?.get(), let code = record["country"] as? String {
                countries[playerID] = code
            }
        }
        return countries
    }

    private func cloudTopTen(_ predicate: NSPredicate, showZip: Bool) async throws -> [LeaderboardEntry] {
        let query = CKQuery(recordType: "Streak", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "score", ascending: false)]
        let (matches, _) = try await database.records(matching: query, resultsLimit: 10)
        let myRecordName = "player-\(GKLocalPlayer.local.teamPlayerID)"
        let records = matches.compactMap { try? $0.1.get() }
        return records.enumerated().map { index, record in
            LeaderboardEntry(id: record.recordID.recordName, rank: index + 1,
                             name: record["nickname"] as? String ?? "Player",
                             score: record["score"] as? Int ?? 0,
                             isMe: record.recordID.recordName == myRecordName,
                             detail: showZip ? zipDetail(record, isMe: record.recordID.recordName == myRecordName) : nil)
        }
    }

    /// Keeps one record per player with their best streak, nickname, country and zip code.
    ///
    /// Runs after every game, at sign-in and when the zip code is found, and uploads only when something
    /// changed since the last successful upload. Earlier versions uploaded only on a new personal best, so a
    /// best saved before the zip code was known never reached the zip code list.
    private func syncCloudBest() async {
        guard isSignedIn, personalBest > 0 else { return }
        let withoutPlace = "\(personalBest)|\(countryCode ?? "")|\(bestZip ?? zipKey ?? "")|"
        let signature = withoutPlace + (bestPlace ?? placeName ?? "")
        guard UserDefaults.standard.string(forKey: Self.syncedKey) != signature else { return }

        let player = GKLocalPlayer.local
        let recordID = CKRecord.ID(recordName: "player-\(player.teamPlayerID)")
        // Start from the stored record so a lower best on this phone never overwrites a higher one.
        let existing: CKRecord?
        do {
            existing = try await database.record(for: recordID)
        } catch let error as CKError where error.code == .unknownItem {
            existing = nil
        } catch {
            return  // Offline or iCloud unavailable: try again later.
        }
        let record = existing ?? CKRecord(recordType: "Streak", recordID: recordID)
        let storedScore = existing?["score"] as? Int ?? 0
        record["nickname"] = player.displayName
        record["score"] = max(personalBest, storedScore)
        if let countryCode { record["country"] = countryCode }

        // The zip code is where the best streak was made, not where the player is now. A higher best
        // from another phone keeps its own zip code.
        if personalBest >= storedScore {
            if bestZip == nil {
                // Best made before the zip code was known (or before this was remembered): keep the zip
                // already on the record, or else use the current one, and stick with it from now on.
                if let recordZip = existing?["zip"] as? String {
                    rememberBestLocation(zip: recordZip, place: existing?["place"] as? String)
                } else if let zipKey {
                    rememberBestLocation(zip: zipKey, place: placeName)
                }
            }
            if let bestZip { record["zip"] = bestZip }
            if let bestPlace { record["place"] = bestPlace }
        }

        if await save(record) {
            UserDefaults.standard.set(signature, forKey: Self.syncedKey)
        } else if record["place"] != nil {
            // The "place" field may not be in the live CloudKit schema yet: save without it.
            record["place"] = nil
            // Remember it without the place, so the place is tried again next time.
            if await save(record) { UserDefaults.standard.set(withoutPlace, forKey: Self.syncedKey) }
        }
    }

    private func save(_ record: CKRecord) async -> Bool {
        guard let result = try? await database.modifyRecords(saving: [record], deleting: [],
                                                             savePolicy: .changedKeys),
              case .success? = result.saveResults[record.recordID] else { return false }
        return true
    }
}

/// Finds the postal code for the player's current position. Only the postal code and country are kept.
@MainActor
final class PostalCodeLocator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var authorizationContinuation: CheckedContinuation<Void, Never>?
    private var locationContinuation: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyKilometer
    }

    func lookUp() async -> CLPlacemark? {
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { continuation in
                authorizationContinuation = continuation
                manager.requestWhenInUseAuthorization()
            }
        }
        let status = manager.authorizationStatus
        guard status == .authorizedWhenInUse || status == .authorizedAlways else { return nil }

        let location: CLLocation? = await withCheckedContinuation { continuation in
            locationContinuation = continuation
            manager.requestLocation()
        }
        guard let location else { return nil }
        return try? await CLGeocoder().reverseGeocodeLocation(location).first
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard self.manager.authorizationStatus != .notDetermined else { return }
            self.authorizationContinuation?.resume()
            self.authorizationContinuation = nil
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        Task { @MainActor in self.finish(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }

    private func finish(_ location: CLLocation?) {
        locationContinuation?.resume(returning: location)
        locationContinuation = nil
    }
}
