import Foundation

/// A named group of related photos. Lives in the app until the user saves it to Photos.
struct Nest: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    /// True once the user has typed their own name; automatic naming then leaves it alone.
    var hasCustomTitle = false
    /// Other fitting names, offered when renaming.
    var suggestions: [String] = []
    /// Photo library identifiers, newest photo first.
    var assetIDs: [String]
    /// The most representative photo in the nest.
    var coverAssetID: String?
    var startDate: Date?
    var endDate: Date?
    /// Identifier of the Photos album this nest was saved to, if any.
    var albumIdentifier: String?
    var isHidden = false

    var photoCount: Int { assetIDs.count }
}

/// Everything PhotoNester remembers between launches.
struct NestSnapshot: Codable, Equatable {
    var nests: [Nest] = []
    /// Photos that were looked at but did not fit any nest.
    var looseAssetIDs: [String] = []
    /// Photos the user removed from a nest by hand. They are never re-nested automatically.
    var dismissedAssetIDs: [String] = []
    var updatedAt: Date?

    var isEmpty: Bool { nests.isEmpty && looseAssetIDs.isEmpty }

    /// Every photo already accounted for, so a refresh only considers new arrivals.
    var knownAssetIDs: Set<String> {
        var known = Set(looseAssetIDs)
        known.formUnion(dismissedAssetIDs)
        for nest in nests { known.formUnion(nest.assetIDs) }
        return known
    }

    /// Drops photos that no longer exist in the library, and nests left empty by that.
    mutating func prune(keeping existing: Set<String>) {
        for index in nests.indices {
            nests[index].assetIDs.removeAll { !existing.contains($0) }
            if let cover = nests[index].coverAssetID, !existing.contains(cover) {
                nests[index].coverAssetID = nests[index].assetIDs.first
            }
        }
        nests.removeAll { $0.assetIDs.isEmpty }
        looseAssetIDs.removeAll { !existing.contains($0) }
        dismissedAssetIDs.removeAll { !existing.contains($0) }
    }
}

/// Reads and writes the snapshot as a small JSON file.
struct NestSnapshotStore {
    let url: URL

    init(directory: URL) {
        url = directory.appendingPathComponent("nests.json")
    }

    func load() -> NestSnapshot {
        guard let data = try? Data(contentsOf: url) else { return NestSnapshot() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(NestSnapshot.self, from: data)) ?? NestSnapshot()
    }

    func save(_ snapshot: NestSnapshot) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(snapshot).write(to: url, options: .atomic)
    }
}
