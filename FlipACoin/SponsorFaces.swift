import Foundation
import Observation
import UIKit
import CloudKit

/// Sponsor artwork for the coin's heads and tails, loaded from the CloudKit public database,
/// so a sponsor can be added, changed or removed without an app update.
///
/// Record type `CoinFace` (public database):
/// - `country`  String, Queryable. Two-letter country code such as "NO", or "ALL" for every country.
/// - `active`   Int64, Queryable. 1 = in use, 0 = switched off.
/// - `name`     String. The sponsor's name, used for VoiceOver ("Heads, Acme").
/// - `heads`    Asset. PNG for the heads side. Leave empty to keep the default heads.
/// - `tails`    Asset. PNG for the tails side. Leave empty to keep the default tails.
/// - `fill`     Int64. 1 = the image is round artwork that covers the whole face inside the rim;
///              0 or empty = a logo shown on the gold coin above the HEADS / TAILS label.
/// - `start`, `end`  Date/Time, optional. The face is only shown between these times.
/// - `priority` Int64, optional. If several faces match, the highest wins.
///
/// A face for the player's own country beats an "ALL" face. With no matching face, or offline
/// before anything was ever downloaded, the app shows the default gold coin.
@MainActor
@Observable
final class SponsorFaces {
    static let shared = SponsorFaces()

    struct Face: Codable, Equatable {
        var id: String
        var name: String
        var country: String
        var fill: Bool
        var start: Date?
        var end: Date?
        var priority: Int
        /// File names in the cache folder.
        var headsFile: String?
        var tailsFile: String?
        /// Server change tag, so unchanged images are not downloaded again.
        var changeTag: String?

        var isLive: Bool {
            let now = Date()
            if let start, now < start { return false }
            if let end, now >= end { return false }
            return true
        }
    }

    /// The face in use right now, or nil for the default coin.
    private(set) var current: Face?
    private(set) var headsImage: UIImage?
    private(set) var tailsImage: UIImage?

    @ObservationIgnored private var candidates: [Face] = []
    @ObservationIgnored private var lastRefresh: Date?
    @ObservationIgnored private var refreshing = false

    private static let savedKey = "sponsorFaces"
    private static let minimumRefreshInterval: TimeInterval = 15 * 60

    private var database: CKDatabase { CKContainer.default().publicCloudDatabase }

    private var countryCode: String { Locale.current.region?.identifier.uppercased() ?? "" }

    private var cacheFolder: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SponsorFaces", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private init() {
        // Show the last downloaded sponsor straight away, even before the network answers.
        if let data = UserDefaults.standard.data(forKey: Self.savedKey),
           let saved = try? JSONDecoder().decode([Face].self, from: data) {
            candidates = saved
        }
        choose()
    }

    /// Image for one side of the coin, or nil to draw the default side.
    func image(heads: Bool) -> UIImage? { heads ? headsImage : tailsImage }

    /// Downloads the current sponsor faces. Cheap to call often: it runs at most every 15 minutes.
    func refresh(force: Bool = false) {
        // A start or end time may have passed since last time, even without new data.
        choose()
        if refreshing { return }
        if !force, let lastRefresh, Date().timeIntervalSince(lastRefresh) < Self.minimumRefreshInterval { return }
        refreshing = true
        Task {
            defer { refreshing = false }
            do {
                try await download()
                lastRefresh = Date()
            } catch {
                // Offline, no iCloud, or the record type does not exist yet: keep what we have.
            }
        }
    }

    // MARK: - Download

    private func download() async throws {
        var countries = ["ALL"]
        if !countryCode.isEmpty { countries.append(countryCode) }
        let predicate = NSPredicate(format: "active == 1 AND country IN %@", countries)
        let query = CKQuery(recordType: "CoinFace", predicate: predicate)
        let (results, _) = try await database.records(matching: query, resultsLimit: 50)

        let old = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        var faces: [Face] = []
        for (_, result) in results {
            guard let record = try? result.get() else { continue }
            let id = record.recordID.recordName
            var face = Face(
                id: id,
                name: record["name"] as? String ?? "",
                country: (record["country"] as? String ?? "ALL").uppercased(),
                fill: (record["fill"] as? Int64 ?? 0) == 1,
                start: record["start"] as? Date,
                end: record["end"] as? Date,
                priority: Int(record["priority"] as? Int64 ?? 0),
                headsFile: nil,
                tailsFile: nil,
                changeTag: record.recordChangeTag
            )
            if let previous = old[id], previous.changeTag == face.changeTag,
               files(of: previous).allSatisfy({ FileManager.default.fileExists(atPath: cacheFolder.appendingPathComponent($0).path) }) {
                face.headsFile = previous.headsFile
                face.tailsFile = previous.tailsFile
            } else {
                let tag = Self.safeName(face.changeTag ?? UUID().uuidString)
                face.headsFile = store(record["heads"] as? CKAsset, as: "\(Self.safeName(id))-\(tag)-heads.png")
                face.tailsFile = store(record["tails"] as? CKAsset, as: "\(Self.safeName(id))-\(tag)-tails.png")
            }
            // A face with no images would look like the default coin; skip it.
            if face.headsFile != nil || face.tailsFile != nil { faces.append(face) }
        }

        candidates = faces
        if let data = try? JSONEncoder().encode(faces) {
            UserDefaults.standard.set(data, forKey: Self.savedKey)
        }
        removeUnusedFiles()
        choose()
    }

    /// Copies a downloaded asset into the cache folder, since CloudKit may delete its own copy.
    private func store(_ asset: CKAsset?, as fileName: String) -> String? {
        guard let source = asset?.fileURL,
              let data = try? Data(contentsOf: source),
              UIImage(data: data) != nil else { return nil }
        let target = cacheFolder.appendingPathComponent(fileName)
        do {
            try data.write(to: target, options: .atomic)
            return fileName
        } catch {
            return nil
        }
    }

    private func files(of face: Face) -> [String] {
        [face.headsFile, face.tailsFile].compactMap { $0 }
    }

    private func removeUnusedFiles() {
        let keep = Set(candidates.flatMap(files(of:)))
        let all = (try? FileManager.default.contentsOfDirectory(atPath: cacheFolder.path)) ?? []
        for file in all where !keep.contains(file) {
            try? FileManager.default.removeItem(at: cacheFolder.appendingPathComponent(file))
        }
    }

    private static func safeName(_ text: String) -> String {
        String(text.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
    }

    // MARK: - Choosing

    /// Picks the best live face: own country before "ALL", then highest priority.
    private func choose() {
        let country = countryCode
        let best = candidates
            .filter { $0.isLive && ($0.country == country || $0.country == "ALL") }
            .max { a, b in
                let aLocal = a.country == country, bLocal = b.country == country
                if aLocal != bLocal { return !aLocal }
                return a.priority < b.priority
            }
        guard best != current || (best != nil && headsImage == nil && tailsImage == nil) else { return }
        current = best
        headsImage = best?.headsFile.flatMap(loadImage)
        tailsImage = best?.tailsFile.flatMap(loadImage)
    }

    private func loadImage(_ fileName: String) -> UIImage? {
        UIImage(contentsOfFile: cacheFolder.appendingPathComponent(fileName).path)
    }
}
