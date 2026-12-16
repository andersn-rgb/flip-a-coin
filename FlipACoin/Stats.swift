import Foundation
import Observation
import CloudKit
import GameKit

/// Flip totals for everyone who plays, shown on the Stats tab.
struct FlipTotals {
    /// How many flips landed heads and tails. Counted from version 1.1 (19), so it can be fewer than the total.
    struct Sides {
        var heads = 0
        var tails = 0
        var total: Int { heads + tails }
        /// Share of heads, 0...1, or nil before any flip was counted.
        var headsShare: Double? { total > 0 ? Double(heads) / Double(total) : nil }
    }

    var today = 0
    var thisYear = 0
    var ever = 0
    var todaySides = Sides()
    var yearSides = Sides()
    var everSides = Sides()
    /// Countries with the most flips ever, most first.
    var topCountries: [(code: String, flips: Int)] = []
}

/// Counts every flip in Decide and Guess, and adds them up for all players.
///
/// Each phone keeps one `FlipCount` record in the CloudKit public database with its own counts and
/// country. The Stats tab reads all records and adds them up. "Today" and "this year" follow Central
/// European Time for everyone, so all players see the same day.
@MainActor
@Observable
final class FlipStats {
    static let recordType = "FlipCount"
    /// Central European Time (CET in winter, CEST in summer).
    static let timeZone = TimeZone(identifier: "Europe/Paris") ?? TimeZone(secondsFromGMT: 3600)!

    private enum Key {
        static let device = "flipsDeviceID"
        static let total = "flipsTotal"
        static let year = "flipsYear"
        static let yearKey = "flipsYearKey"
        static let day = "flipsDay"
        static let dayKey = "flipsDayKey"
        static let synced = "flipsSynced"
        static let heads = "headsTotal", tails = "tailsTotal"
        static let yearHeads = "headsYear", yearTails = "tailsYear"
        static let dayHeads = "headsDay", dayTails = "tailsDay"
    }

    /// The six heads and tails fields, in the order of `Key` above and of the CloudKit fields.
    private static let sideKeys = [Key.heads, Key.tails, Key.yearHeads, Key.yearTails, Key.dayHeads, Key.dayTails]
    private static let sideFields = ["heads", "tails", "yearHeads", "yearTails", "todayHeads", "todayTails"]

    private let defaults = UserDefaults.standard
    /// This phone's flips ever.
    private(set) var myTotal: Int

    @ObservationIgnored private var syncTask: Task<Void, Never>?
    private var database: CKDatabase { CKContainer.default().publicCloudDatabase }

    init() {
        myTotal = UserDefaults.standard.integer(forKey: Key.total)
    }

    /// A random id for this phone's record. It is not linked to the player's name or Apple Account.
    private var deviceID: String {
        if let id = defaults.string(forKey: Key.device) { return id }
        let id = UUID().uuidString
        defaults.set(id, forKey: Key.device)
        return id
    }

    // MARK: Sanity limits

    /// The most flips one phone can plausibly make in a day. A flip takes 1.4 seconds, so even tapping
    /// non-stop for 8 hours gives about 20,000.
    static let maxFlipsPerDay = 20_000
    /// Flip counting started with version 1.1 in December 2026.
    static let countingStarted = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: timeZone,
                                                year: 2026, month: 12, day: 1).date ?? .distantPast

    /// False for a phone whose counts are impossible, for example made up by editing the app's files.
    /// Such phones are left out of every number on the Stats tab.
    static func isPlausible(_ record: CKRecord, now: Date = .now) -> Bool {
        func value(_ field: String) -> Int { record[field] as? Int ?? 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let daysSinceStart = (calendar.dateComponents([.day], from: countingStarted, to: now).day ?? 0) + 1
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: now) ?? 366

        let total = value("total"), year = value("year"), today = value("today")
        let counts = [total, year, today] + sideFields.map(value)
        guard counts.allSatisfy({ $0 >= 0 }) else { return false }
        let isThisYear = record["yearKey"] as? String == keys(for: now).year
        guard today <= maxFlipsPerDay,
              !isThisYear || year <= maxFlipsPerDay * min(dayOfYear, daysSinceStart),
              total <= maxFlipsPerDay * daysSinceStart else { return false }
        // Today is part of this year, which is part of ever; heads and tails are part of each.
        guard !isThisYear || today <= year,
              year <= total,
              value("heads") + value("tails") <= total,
              value("yearHeads") + value("yearTails") <= year,
              value("todayHeads") + value("todayTails") <= today else { return false }
        return true
    }

    /// "2026-12-15" and "2026" in Central European Time.
    static func keys(for date: Date = .now) -> (day: String, year: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let year = parts.year ?? 0
        return (String(format: "%04d-%02d-%02d", year, parts.month ?? 0, parts.day ?? 0), String(year))
    }

    /// This phone's counts, with today and this year reset when the day or year has changed.
    private func localCounts() -> (total: Int, year: Int, yearKey: String, day: Int, dayKey: String) {
        let now = Self.keys()
        let year = defaults.string(forKey: Key.yearKey) == now.year ? defaults.integer(forKey: Key.year) : 0
        let day = defaults.string(forKey: Key.dayKey) == now.day ? defaults.integer(forKey: Key.day) : 0
        return (defaults.integer(forKey: Key.total), year, now.year, day, now.day)
    }

    /// This phone's heads and tails counts (ever, this year, today), with today and this year reset when
    /// the day or year has changed. Call before `recordFlip` stores the new day and year.
    private func localSides() -> [Int] {
        let now = Self.keys()
        let sameYear = defaults.string(forKey: Key.yearKey) == now.year
        let sameDay = defaults.string(forKey: Key.dayKey) == now.day
        return Self.sideKeys.enumerated().map { index, key in
            if index >= 4 && !sameDay { return 0 }
            if index >= 2 && index < 4 && !sameYear { return 0 }
            return defaults.integer(forKey: key)
        }
    }

    // MARK: Counting

    @ObservationIgnored private var lastFlip: Date?

    /// Call once for every flip. Flips faster than the coin animation allows are ignored.
    func recordFlip(heads: Bool) {
        if let lastFlip, Date.now.timeIntervalSince(lastFlip) < 1.2 { return }
        lastFlip = .now
        var sides = localSides()
        for index in stride(from: heads ? 0 : 1, to: 6, by: 2) { sides[index] += 1 }
        for (key, value) in zip(Self.sideKeys, sides) { defaults.set(value, forKey: key) }

        let counts = localCounts()
        defaults.set(counts.total + 1, forKey: Key.total)
        defaults.set(counts.year + 1, forKey: Key.year)
        defaults.set(counts.yearKey, forKey: Key.yearKey)
        defaults.set(counts.day + 1, forKey: Key.day)
        defaults.set(counts.dayKey, forKey: Key.dayKey)
        myTotal = counts.total + 1

        // Upload a few seconds after the last flip, not on every flip.
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await sync()
        }
    }

    /// Uploads this phone's counts if they changed since the last upload. Needs an iCloud account;
    /// without one the counts stay on the phone and are uploaded later.
    func sync() async {
        let counts = localCounts()
        let sides = localSides()
        let country = Locale.current.region?.identifier ?? ""
        let signature = "\(counts.total)|\(counts.year)|\(counts.yearKey)|\(counts.day)|\(counts.dayKey)|\(country)|"
            + sides.map(String.init).joined(separator: ",")
        guard counts.total > 0, defaults.string(forKey: Key.synced) != signature else { return }

        let id = CKRecord.ID(recordName: "flips-\(deviceID)")
        let record = CKRecord(recordType: Self.recordType, recordID: id)
        record["total"] = counts.total
        record["year"] = counts.year
        record["yearKey"] = counts.yearKey
        record["today"] = counts.day
        record["day"] = counts.dayKey
        if !country.isEmpty { record["country"] = country }
        for (field, value) in zip(Self.sideFields, sides) { record[field] = value }
        // The Game Center player, so a banned player's flips can be left out.
        if GKLocalPlayer.local.isAuthenticated { record["player"] = GKLocalPlayer.local.teamPlayerID }

        // The record holds this phone's full counts, so it can simply replace what is stored.
        var saved = await save(record)
        if !saved, record["player"] != nil {
            // "player" may not be in the live CloudKit schema yet: save without it.
            record["player"] = nil
            saved = await save(record)
        }
        if saved {
            defaults.set(signature, forKey: Key.synced)
        } else {
            // The heads and tails fields may not be in the live CloudKit schema yet: save without them,
            // and keep the signature unchanged so they are sent again next time.
            for field in Self.sideFields { record[field] = nil }
            _ = await save(record)
        }
    }

    private func save(_ record: CKRecord) async -> Bool {
        guard let result = try? await database.modifyRecords(saving: [record], deleting: [],
                                                             savePolicy: .allKeys),
              case .success? = result.saveResults[record.recordID] else { return false }
        return true
    }

    // MARK: Totals for everyone

    /// Adds up the counts from every phone. Throws when they cannot be loaded.
    func loadTotals() async throws -> FlipTotals {
        syncTask?.cancel()
        await sync()

        let now = Self.keys()
        var totals = FlipTotals()
        var countries: [String: Int] = [:]

        let query = CKQuery(recordType: Self.recordType, predicate: NSPredicate(format: "total > 0"))
        let keys = ["total", "year", "yearKey", "today", "day", "country", "player"] + Self.sideFields
        let banned = await BanList.shared.players()
        var (matches, cursor) = try await database.records(matching: query, desiredKeys: keys, resultsLimit: 400)
        var pages = 1
        while true {
            for case .success(let record) in matches.map(\.1) where Self.isPlausible(record)
                && !banned.contains(record["player"] as? String ?? "") {
                let total = record["total"] as? Int ?? 0
                totals.ever += total
                func value(_ field: String) -> Int { record[field] as? Int ?? 0 }
                totals.everSides.heads += value("heads")
                totals.everSides.tails += value("tails")
                if record["yearKey"] as? String == now.year {
                    totals.thisYear += value("year")
                    totals.yearSides.heads += value("yearHeads")
                    totals.yearSides.tails += value("yearTails")
                }
                if record["day"] as? String == now.day {
                    totals.today += value("today")
                    totals.todaySides.heads += value("todayHeads")
                    totals.todaySides.tails += value("todayTails")
                }
                // Phones without a region setting count as their own "Unknown" country ("").
                countries[record["country"] as? String ?? "", default: 0] += total
            }
            // Stop after 25 pages (10,000 phones) so the tab always opens quickly.
            guard let next = cursor, pages < 25 else { break }
            (matches, cursor) = try await database.records(continuingMatchFrom: next, desiredKeys: keys,
                                                           resultsLimit: 400)
            pages += 1
        }

        totals.topCountries = countries
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(5)
            .map { (code: $0.key, flips: $0.value) }
        return totals
    }
}
