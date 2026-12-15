import Foundation
import Observation
import CloudKit

/// Flip totals for everyone who plays, shown on the Stats tab.
struct FlipTotals {
    var today = 0
    var thisYear = 0
    var ever = 0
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
    }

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

    // MARK: Counting

    /// Call once for every flip.
    func recordFlip() {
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
        let country = Locale.current.region?.identifier ?? ""
        let signature = "\(counts.total)|\(counts.year)|\(counts.yearKey)|\(counts.day)|\(counts.dayKey)|\(country)"
        guard counts.total > 0, defaults.string(forKey: Key.synced) != signature else { return }

        let id = CKRecord.ID(recordName: "flips-\(deviceID)")
        let record = CKRecord(recordType: Self.recordType, recordID: id)
        record["total"] = counts.total
        record["year"] = counts.year
        record["yearKey"] = counts.yearKey
        record["today"] = counts.day
        record["day"] = counts.dayKey
        if !country.isEmpty { record["country"] = country }

        // The record holds this phone's full counts, so it can simply replace what is stored.
        guard let result = try? await database.modifyRecords(saving: [record], deleting: [],
                                                             savePolicy: .allKeys),
              case .success? = result.saveResults[id] else { return }
        defaults.set(signature, forKey: Key.synced)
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
        let keys = ["total", "year", "yearKey", "today", "day", "country"]
        var (matches, cursor) = try await database.records(matching: query, desiredKeys: keys, resultsLimit: 400)
        var pages = 1
        while true {
            for case .success(let record) in matches.map(\.1) {
                let total = record["total"] as? Int ?? 0
                totals.ever += total
                if record["yearKey"] as? String == now.year { totals.thisYear += record["year"] as? Int ?? 0 }
                if record["day"] as? String == now.day { totals.today += record["today"] as? Int ?? 0 }
                if let country = record["country"] as? String { countries[country, default: 0] += total }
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
