import Foundation
import Observation
import UIKit
import GameKit
import CloudKit
import Security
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

/// Turns a country code such as "NO" into a flag and name, such as "🇳🇴 Norway". An empty code means the
/// country is not known, shown as "🏳️ Unknown".
func countryLabel(_ code: String) -> String {
    guard !code.isEmpty else { return "🏳️ Unknown" }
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
    private static let syncedKey = "cloudSyncedBest2"  // "2": re-checks every record once against Game Center
    private static let bestZipKey = "bestStreakZip"
    private static let bestPlaceKey = "bestStreakPlace"

    private(set) var isSignedIn = false
    /// Kept in the Keychain, not the app's settings file, so it can't be changed by editing a backup.
    private(set) var personalBest = SecureStore.int(HighScoreService.bestKey, migratingFromDefaults: true)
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

    /// Best streak per zip code ("NO-0150"), and what has been uploaded for each.
    private static let zipBestsKey = "zipBests"
    private static let zipPlacesKey = "zipPlaces"
    private static let zipSyncedKey = "zipBestsSynced2"
    @ObservationIgnored private var zipBests = SecureStore.intDictionary(HighScoreService.zipBestsKey, migratingFromDefaults: true)
    @ObservationIgnored private var zipPlaces = UserDefaults.standard.dictionary(forKey: HighScoreService.zipPlacesKey) as? [String: String] ?? [:]

    @ObservationIgnored private let locator = PostalCodeLocator()
    @ObservationIgnored private var lastLookUp: Date?
    @ObservationIgnored private var lookUpTask: Task<Void, Never>?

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
                    Task {
                        await self?.syncCloudBest()
                        await self?.syncZipBests()
                    }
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

    /// Finds the player's postal code from their location, at most once a minute. Only the postal code is
    /// kept. Only used for the zip code lists, so it is skipped for players not signed in to Game Center.
    func lookUpPostalCodeIfNeeded() {
        Task { await refreshPostalCode(maxAge: 60) }
    }

    /// Looks the postal code up again if the last look-up is older than `maxAge` seconds, so a player who
    /// travels gets the zip code they are in now.
    private func refreshPostalCode(maxAge: TimeInterval) async {
        guard isSignedIn else { return }
        if let lookUpTask { return await lookUpTask.value }
        if let lastLookUp, Date.now.timeIntervalSince(lastLookUp) < maxAge { return }
        let task = Task {
            if let place = await locator.lookUp(), let code = place.postalCode {
                if let location = place.location { checkTravel(to: location) }
                postalCode = code
                placeName = place.locality
                postalCountry = place.isoCountryCode
                lastLookUp = .now
            }
        }
        lookUpTask = task
        await task.value
        lookUpTask = nil
        // The zip code may arrive after a best streak was already saved without it.
        await syncCloudBest()
    }

    // MARK: Impossible travel

    /// Faster than a passenger plane, in km per hour.
    private static let maxSpeed = 1_000.0
    private static let lastPlaceKey = "lastPlace"        // "latitude,longitude,time"
    private static let trustedAfterKey = "zipTrustedAfter"

    private var zipStreaksAllowed: Bool {
        Date.now.timeIntervalSince1970 >= Double(SecureStore.int(Self.trustedAfterKey, migratingFromDefaults: false))
    }

    /// Compares the new position with the last one. A jump that no car or plane could make in the time
    /// between them pauses zip code streaks until the trip would have been possible.
    private func checkTravel(to location: CLLocation) {
        let now = Date.now
        defer {
            let value = "\(location.coordinate.latitude),\(location.coordinate.longitude),\(now.timeIntervalSince1970)"
            SecureStore.setData(Data(value.utf8), for: Self.lastPlaceKey)
        }
        guard let data = SecureStore.data(Self.lastPlaceKey) else { return }
        let parts = String(decoding: data, as: UTF8.self).split(separator: ",").compactMap { Double($0) }
        guard parts.count == 3 else { return }
        let previous = CLLocation(latitude: parts[0], longitude: parts[1])
        let km = location.distance(from: previous) / 1_000
        let hours = max(now.timeIntervalSince1970 - parts[2], 0) / 3_600
        // Small jumps are normal GPS noise.
        guard km > 100, km / max(hours, 0.0001) > Self.maxSpeed else { return }
        let possibleAt = parts[2] + km / Self.maxSpeed * 3_600
        SecureStore.set(Int(possibleAt.rounded(.up)), for: Self.trustedAfterKey)
    }

    // MARK: Finishing a game

    /// Saves the streak and returns how it compares with each list. Returns an empty array if
    /// nothing could be loaded (no network, lists not set up yet).
    func finishGame(streak: Int) async -> [BoardResult] {
        // Make sure the zip code is where the player is now, in case they have moved.
        await refreshPostalCode(maxAge: 30)

        let previousZipBest = zipKey.flatMap { zipBests[$0] } ?? 0
        // After an impossible jump in location (a faked GPS position), zip code streaks are not saved
        // until enough time has passed for the trip to be possible.
        let isZipBest = zipKey != nil && streak > previousZipBest && zipStreaksAllowed
        if let zipKey, isZipBest {
            zipBests[zipKey] = streak
            if let placeName { zipPlaces[zipKey] = placeName }
            SecureStore.set(zipBests, for: Self.zipBestsKey)
            UserDefaults.standard.set(zipPlaces, forKey: Self.zipPlacesKey)
        }
        if streak > personalBest {
            personalBest = streak
            SecureStore.set(streak, for: Self.bestKey)
            // A new best belongs to the zip code it was made in.
            rememberBestLocation(zip: zipKey, place: placeName)
        }
        guard isSignedIn else { return [] }

        // Load each list's current best before saving, so "New high score" means this game beat it.
        async let global = globalResult(streak: streak)
        async let country = countryResult(streak: streak)
        async let zip = zipResult(streak: streak, isZipBest: isZipBest)
        let results = [await zip, await country, await global].compactMap { $0 }

        await syncCloudBest()
        await syncZipBests()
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

    private func zipResult(streak: Int, isZipBest: Bool) async -> BoardResult? {
        guard let key = zipKey, let postalCode else { return nil }
        let predicate = NSPredicate(format: "zip == %@", key)
        guard let result = await cloudResult(scope: .zip, title: postalCode, predicate: predicate,
                                             streak: streak) else { return nil }
        // Only a new best for this zip code is saved to its list.
        guard result.madeIt, !isZipBest else { return result }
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
            let (matches, _) = try await database.records(matching: query, resultsLimit: 10)
            let check = await scoreCheck()
            let best = matches.compactMap { try? $0.1.get() }
                .compactMap { record in check.score(of: record).map { (record, $0) } }
                .max { $0.1 < $1.1 }
            let bestScore = best?.1
            let holder = best?.0["nickname"] as? String
            return BoardResult(scope: scope, title: title,
                               recordScore: bestScore, recordHolder: holder,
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
            // Read the whole leaderboard, 100 players at a time (at most 2,000 players so it stays quick).
            var loaded: [GKLeaderboard.Entry] = []
            while loaded.count < 2_000 {
                let (_, page, total) = try await board.loadEntries(
                    for: .global, timeScope: .allTime, range: NSRange(location: loaded.count + 1, length: 100))
                loaded += page
                if page.count < 100 || loaded.count >= total { break }
            }
            let banned = await BanList.shared.players()
            let allowed = loaded.filter { !banned.contains($0.player.teamPlayerID) }
            let me = GKLocalPlayer.local.teamPlayerID
            let playerCountries = await countries(of: allowed.map(\.player))
            // One row per country: the best player from each country that has played, with players
            // without a known country counted as one "Unknown" country. The list is already best first.
            var seen = Set<String>()
            let entries = allowed.filter { entry in
                seen.insert(playerCountries[entry.player.teamPlayerID] ?? "").inserted
            }
            return entries.enumerated().map { index, entry in
                LeaderboardEntry(id: entry.player.teamPlayerID, rank: index + 1,
                                 name: entry.player.displayName, score: entry.score,
                                 isMe: entry.player.teamPlayerID == me,
                                 detail: countryLabel(playerCountries[entry.player.teamPlayerID] ?? ""))
            }
        case .country:
            guard let countryCode else { return [] }
            return try await cloudTopTen(NSPredicate(format: "country == %@", countryCode), showZip: true)
        case .zip:
            guard let zipKey else { return [] }
            return try await zipTopTen(zipKey)
        }
    }

    /// Country codes for Game Center players, read from their CloudKit records. Players without one are left out.
    ///
    /// First by record name ("player-<id>"). Game Center does not always give the same player ID for other
    /// players as their own phone sees, so players not found that way are matched by their Game Center name
    /// among the main streak records.
    private func countries(of players: [GKPlayer]) async -> [String: String] {
        let playerIDs = players.map(\.teamPlayerID)
        var countries: [String: String] = [:]
        // CloudKit takes up to 400 records per request.
        for start in stride(from: 0, to: playerIDs.count, by: 200) {
            let chunk = Array(playerIDs[start..<min(start + 200, playerIDs.count)])
            let ids = chunk.map { CKRecord.ID(recordName: "player-\($0)") }
            guard let results = try? await database.records(for: ids, desiredKeys: ["country"]) else { continue }
            for playerID in chunk {
                let id = CKRecord.ID(recordName: "player-\(playerID)")
                if let record = try? results[id]?.get(), let code = record["country"] as? String {
                    countries[playerID] = code
                }
            }
        }

        let missing = players.filter { countries[$0.teamPlayerID] == nil }
        guard !missing.isEmpty else { return countries }
        let query = CKQuery(recordType: "Streak", predicate: NSPredicate(format: "score > 0"))
        query.sortDescriptors = [NSSortDescriptor(key: "score", ascending: false)]
        guard let result = try? await database.records(matching: query, desiredKeys: ["nickname", "country"],
                                                         resultsLimit: 400) else { return countries }
        var byName: [String: String] = [:]
        for case .success(let record) in result.matchResults.map(\.1)
            where record.recordID.recordName.hasPrefix("player-") {
            if let name = record["nickname"] as? String, let code = record["country"] as? String,
               byName[name] == nil {
                byName[name] = code
            }
        }
        for player in missing {
            if let code = byName[player.displayName] { countries[player.teamPlayerID] = code }
        }
        return countries
    }

    private func cloudTopTen(_ predicate: NSPredicate, showZip: Bool) async throws -> [LeaderboardEntry] {
        let query = CKQuery(recordType: "Streak", predicate: predicate)
        query.sortDescriptors = [NSSortDescriptor(key: "score", ascending: false)]
        let (matches, _) = try await database.records(matching: query, resultsLimit: 40)
        let myRecordName = "player-\(GKLocalPlayer.local.teamPlayerID)"
        let check = await scoreCheck()
        let records = matches.compactMap { try? $0.1.get() }
            .compactMap { record in check.score(of: record).map { (record, $0) } }
            .sorted { $0.1 > $1.1 }
            .prefix(10)
        return records.enumerated().map { index, item in
            let (record, score) = item
            return LeaderboardEntry(id: record.recordID.recordName, rank: index + 1,
                             name: record["nickname"] as? String ?? "Player",
                             score: score,
                             isMe: record.recordID.recordName == myRecordName,
                             detail: showZip ? zipDetail(record, isMe: record.recordID.recordName == myRecordName) : nil)
        }
    }

    /// Top 10 for one zip code. A player can be on many zip code lists: their best for each zip code is a
    /// separate record named "zip-<zip>-<player>". Older builds only kept the main "player-<player>" record,
    /// which also carries a zip code, so both are read and each player is shown once, with their best.
    private func zipTopTen(_ key: String) async throws -> [LeaderboardEntry] {
        let query = CKQuery(recordType: "Streak", predicate: NSPredicate(format: "zip == %@", key))
        query.sortDescriptors = [NSSortDescriptor(key: "score", ascending: false)]
        let (matches, _) = try await database.records(matching: query, resultsLimit: 60)
        let me = GKLocalPlayer.local.teamPlayerID
        let check = await scoreCheck()
        var seen = Set<String>()
        var entries: [LeaderboardEntry] = []
        let checked = matches.compactMap { try? $0.1.get() }
            .compactMap { record in check.score(of: record).map { (record, $0) } }
            .sorted { $0.1 > $1.1 }
        for (record, score) in checked {
            let name = record.recordID.recordName
            let player: String
            if name.hasPrefix("player-") {
                player = String(name.dropFirst("player-".count))
            } else if name.hasPrefix("zip-\(key)-") {
                player = String(name.dropFirst("zip-\(key)-".count))
            } else {
                player = name
            }
            guard seen.insert(player).inserted else { continue }
            entries.append(LeaderboardEntry(id: player, rank: entries.count + 1,
                                            name: record["nickname"] as? String ?? "Player",
                                            score: score,
                                            isMe: player == me))
            if entries.count == 10 { break }
        }
        return entries
    }

    /// Checks iCloud scores against Game Center, which only accepts scores sent by the app after a real game.
    /// Loads the global top 100 once per list.
    private func scoreCheck() async -> ScoreCheck {
        let banned = await BanList.shared.players()
        guard let board = try? await GKLeaderboard.loadLeaderboards(IDs: [Self.leaderboardID]).first,
              let result = try? await board.loadEntries(for: .global, timeScope: .allTime,
                                                        range: NSRange(location: 1, length: 100))
        else { return ScoreCheck(scores: nil, isComplete: false, banned: banned) }
        let entries = result.1
        var scores: [String: Int] = [:]
        var byName: [String: Int] = [:]
        for entry in entries + [result.0].compactMap({ $0 }) {
            scores[entry.player.teamPlayerID] = entry.score
            byName[entry.player.displayName] = max(byName[entry.player.displayName] ?? 0, entry.score)
        }
        return ScoreCheck(scores: scores, isComplete: entries.count < 100,
                          lowest: entries.last?.score ?? 0, banned: banned, byName: byName)
    }

    /// The 10 players who hold the #1 streak in the most zip codes, for the Stats tab. Reads every streak record and, for each
    /// zip code, finds the best score; players who share the best score all count as #1 there.
    func zipLeaders() async throws -> [LeaderboardEntry] {
        let query = CKQuery(recordType: "Streak", predicate: NSPredicate(format: "score > 0"))
        let keys = ["nickname", "score", "zip", "player"]
        var best: [String: (score: Int, players: Set<String>)] = [:]
        var names: [String: String] = [:]
        let check = await scoreCheck()

        var (matches, cursor) = try await database.records(matching: query, desiredKeys: keys, resultsLimit: 400)
        var pages = 1
        while true {
            for case .success(let record) in matches.map(\.1) {
                guard let zip = record["zip"] as? String, let score = check.score(of: record), score > 0,
                      let player = Self.playerID(of: record, zip: zip) else { continue }
                if let nickname = record["nickname"] as? String { names[player] = nickname }
                let current = best[zip]
                if current == nil || score > current!.score {
                    best[zip] = (score, [player])
                } else if score == current!.score {
                    best[zip]!.players.insert(player)
                }
            }
            // Stop after 25 pages (10,000 records) so the tab always opens quickly.
            guard let next = cursor, pages < 25 else { break }
            (matches, cursor) = try await database.records(continuingMatchFrom: next, desiredKeys: keys,
                                                           resultsLimit: 400)
            pages += 1
        }

        var counts: [String: Int] = [:]
        for (_, holders) in best {
            for player in holders.players { counts[player, default: 0] += 1 }
        }
        let me = GKLocalPlayer.local.teamPlayerID
        let ranked = counts
            .sorted { $0.value != $1.value ? $0.value > $1.value
                                           : (names[$0.key] ?? "") < (names[$1.key] ?? "") }
            .prefix(10)
        return ranked.enumerated().map { index, item in
            LeaderboardEntry(id: item.key, rank: index + 1, name: names[item.key] ?? "Player",
                             score: item.value, isMe: item.key == me,
                             detail: item.value == 1 ? "1 zip code" : "\(item.value) zip codes")
        }
    }

    /// The Game Center player a streak record belongs to: the "player" field, or else from the record's name,
    /// "player-<player>" for a player's main record and "zip-<zip>-<player>" for a zip code record.
    private static func playerID(of record: CKRecord, zip: String) -> String? {
        if let player = record["player"] as? String { return player }
        let name = record.recordID.recordName
        if name.hasPrefix("player-") { return String(name.dropFirst("player-".count)) }
        if name.hasPrefix("zip-\(zip)-") { return String(name.dropFirst("zip-\(zip)-".count)) }
        return nil
    }

    /// The player's best streak as Game Center has it. Game Center only takes scores the app submits at the
    /// end of a real game, so unlike the numbers saved on the phone it can't be edited by hand. Every score
    /// sent to the iCloud lists is capped at this. Nil when Game Center can't be reached.
    private func verifiedBest() async -> Int? {
        guard let board = try? await GKLeaderboard.loadLeaderboards(IDs: [Self.leaderboardID]).first,
              let result = try? await board.loadEntries(for: [GKLocalPlayer.local], timeScope: .allTime)
        else { return nil }
        return result.0?.score ?? 0
    }

    /// Uploads the best streak for each zip code the player has played in, one record per zip code.
    /// These records have no country, so they never show up twice on the country list. Each also names its
    /// player, ready for a future "most zip codes led" list.
    private func syncZipBests() async {
        guard isSignedIn else { return }
        var synced = UserDefaults.standard.dictionary(forKey: Self.zipSyncedKey) as? [String: Int] ?? [:]
        guard zipBests.contains(where: { $0.value > (synced[$0.key] ?? 0) }),
              let verified = await verifiedBest() else { return }
        let player = GKLocalPlayer.local
        for (zip, localBest) in zipBests where localBest > (synced[zip] ?? 0) {
            let best = min(localBest, verified)
            let recordID = CKRecord.ID(recordName: "zip-\(zip)-\(player.teamPlayerID)")
            let existing: CKRecord?
            do {
                existing = try await database.record(for: recordID)
            } catch let error as CKError where error.code == .unknownItem {
                existing = nil
            } catch {
                return  // Offline or iCloud unavailable: try again later.
            }
            let record = existing ?? CKRecord(recordType: "Streak", recordID: recordID)
            record["nickname"] = player.displayName
            // Also lowers a stored score that is higher than Game Center allows.
            record["score"] = min(max(best, existing?["score"] as? Int ?? 0), verified)
            record["zip"] = zip
            if let place = zipPlaces[zip] { record["place"] = place }
            // Who holds the record, so a later list can count how many zip codes each player leads.
            record["player"] = player.teamPlayerID

            var saved = await save(record)
            if !saved {
                // "player" may not be in the live CloudKit schema yet: save without it.
                record["player"] = nil
                saved = await save(record)
            }
            if !saved, record["place"] != nil {
                record["place"] = nil
                saved = await save(record)
            }
            guard saved else { return }
            // A capped score is tried again next time, in case Game Center was a few seconds behind.
            synced[zip] = best
            UserDefaults.standard.set(synced, forKey: Self.zipSyncedKey)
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
        guard UserDefaults.standard.string(forKey: Self.syncedKey) != signature,
              let verified = await verifiedBest() else { return }
        let bestToSave = min(personalBest, verified)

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
        // Never above Game Center's best, which also lowers a stored score that was raised by hand.
        record["score"] = min(max(bestToSave, storedScore), verified)
        if let countryCode { record["country"] = countryCode }

        // The zip code is where the best streak was made, not where the player is now. A higher best
        // from another phone keeps its own zip code.
        if bestToSave >= storedScore {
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

        // A capped score is tried again next time, in case Game Center was a few seconds behind.
        let done = bestToSave == personalBest
        if await save(record) {
            if done { UserDefaults.standard.set(signature, forKey: Self.syncedKey) }
        } else if record["place"] != nil {
            // The "place" field may not be in the live CloudKit schema yet: save without it.
            record["place"] = nil
            // Remember it without the place, so the place is tried again next time.
            if await save(record), done { UserDefaults.standard.set(withoutPlace, forKey: Self.syncedKey) }
        }
    }

    private func save(_ record: CKRecord) async -> Bool {
        guard let result = try? await database.modifyRecords(saving: [record], deleting: [],
                                                             savePolicy: .changedKeys),
              case .success? = result.saveResults[record.recordID] else { return false }
        return true
    }
}

/// Decides which score to show for an iCloud record, using the players' Game Center bests.
///
/// - A player found in Game Center is shown with at most their Game Center best.
/// - A player not found is hidden when Game Center's list is complete (fewer than 100 players), or when their
///   score is high enough that they should have been in the top 100. Otherwise they can't be checked and are shown.
/// - If Game Center can't be reached, scores are shown as they are.
struct ScoreCheck {
    let scores: [String: Int]?
    let isComplete: Bool
    var lowest = 0
    var banned: Set<String> = []
    /// Game Center bests by player name, for players whose Game Center ID differs from their record's.
    var byName: [String: Int] = [:]

    func score(of record: CKRecord) -> Int? {
        guard let stored = record["score"] as? Int else { return nil }
        if let player = Self.player(of: record), banned.contains(player) { return nil }
        guard let scores else { return stored }
        guard let player = Self.player(of: record) else { return nil }
        if let verified = scores[player] ?? (record["nickname"] as? String).flatMap({ byName[$0] }) {
            let score = min(stored, verified)
            return score > 0 ? score : nil
        }
        if isComplete || stored > lowest { return nil }
        return stored
    }

    /// The Game Center player a streak record belongs to.
    static func player(of record: CKRecord) -> String? {
        if let player = record["player"] as? String { return player }
        let name = record.recordID.recordName
        if name.hasPrefix("player-") { return String(name.dropFirst("player-".count)) }
        if let zip = record["zip"] as? String, name.hasPrefix("zip-\(zip)-") {
            return String(name.dropFirst("zip-\(zip)-".count))
        }
        return nil
    }
}

/// Players Anders has banned. He adds a `Banned` record in CloudKit Console with the player's Game Center
/// ID in its `player` field; players can read these records but not create or change them.
actor BanList {
    static let shared = BanList()
    private var cached: Set<String> = []
    private var loadedAt: Date?

    /// The banned player IDs, loaded at most every 5 minutes. Empty if the list can't be loaded.
    func players() async -> Set<String> {
        if let loadedAt, Date.now.timeIntervalSince(loadedAt) < 300 { return cached }
        let query = CKQuery(recordType: "Banned", predicate: NSPredicate(value: true))
        guard let result = try? await CKContainer.default().publicCloudDatabase
            .records(matching: query, desiredKeys: ["player"], resultsLimit: 400) else { return cached }
        cached = Set(result.matchResults.compactMap { try? $0.1.get()["player"] as? String })
        loadedAt = .now
        return cached
    }
}

/// Small values kept in the Keychain instead of the app's settings file, which can be edited in a backup.
enum SecureStore {
    private static let service = "flipacoin.scores"

    static func data(_ key: String) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func setData(_ data: Data, for key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        let update: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        if SecItemUpdate(query as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(update) { $1 } as CFDictionary, nil)
        }
    }

    static func set(_ value: Int, for key: String) {
        setData(Data(String(value).utf8), for: key)
    }

    static func set(_ value: [String: Int], for key: String) {
        if let data = try? JSONEncoder().encode(value) { setData(data, for: key) }
    }

    /// Reads a number. The first time, a number from older builds is moved over from the settings file.
    static func int(_ key: String, migratingFromDefaults: Bool) -> Int {
        if let data = data(key), let value = Int(String(decoding: data, as: UTF8.self)) { return value }
        let old = UserDefaults.standard.integer(forKey: key)
        if migratingFromDefaults {
            set(old, for: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        return old
    }

    static func intDictionary(_ key: String, migratingFromDefaults: Bool) -> [String: Int] {
        if let data = data(key), let value = try? JSONDecoder().decode([String: Int].self, from: data) {
            return value
        }
        let old = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        if migratingFromDefaults {
            set(old, for: key)
            UserDefaults.standard.removeObject(forKey: key)
        }
        return old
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
