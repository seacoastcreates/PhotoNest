import Foundation

/// On-disk cache of photo embeddings, keyed by photo library identifier.
///
/// Scanning a photo is the slow part of nesting. Keeping the result means every photo is
/// only ever analyzed once: a scan can be interrupted and resumed, and later refreshes
/// only look at photos that are new.
///
/// Not thread-safe. Use from one queue at a time.
final class EmbeddingStore {
    /// Bump when the model or preprocessing changes, so stale embeddings are discarded.
    static let modelVersion = "clip-vit-b32-projected-v2"

    let dimension: Int
    private(set) var ids: [String] = []
    private var rowByID: [String: Int] = [:]
    private var vectors: [Float] = []
    private var unsavedChanges = false

    private let manifestURL: URL
    private let vectorsURL: URL

    private struct Manifest: Codable {
        var modelVersion: String
        var dimension: Int
        var ids: [String]
    }

    init(directory: URL, dimension: Int = 512) {
        self.dimension = dimension
        manifestURL = directory.appendingPathComponent("embeddings.json")
        vectorsURL = directory.appendingPathComponent("embeddings.bin")
        load()
    }

    var count: Int { ids.count }

    func contains(_ id: String) -> Bool { rowByID[id] != nil }

    func vector(for id: String) -> ArraySlice<Float>? {
        guard let row = rowByID[id] else { return nil }
        return vectors[(row * dimension)..<((row + 1) * dimension)]
    }

    func insert(id: String, vector: [Float]) {
        guard vector.count == dimension, rowByID[id] == nil else { return }
        rowByID[id] = ids.count
        ids.append(id)
        vectors.append(contentsOf: vector)
        unsavedChanges = true
    }

    /// Forgets photos that are no longer in the library.
    func prune(keeping existing: Set<String>) {
        guard ids.contains(where: { !existing.contains($0) }) else { return }
        var keptIDs = [String]()
        var keptVectors = [Float]()
        keptVectors.reserveCapacity(vectors.count)
        for (row, id) in ids.enumerated() where existing.contains(id) {
            keptIDs.append(id)
            keptVectors.append(contentsOf: vectors[(row * dimension)..<((row + 1) * dimension)])
        }
        ids = keptIDs
        vectors = keptVectors
        rowByID = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        unsavedChanges = true
    }

    func removeAll() {
        ids = []
        vectors = []
        rowByID = [:]
        unsavedChanges = true
    }

    /// Writes pending changes. The vectors go first, so an interrupted save can only
    /// leave extra vector data behind, which `load` ignores.
    func save() throws {
        guard unsavedChanges else { return }
        let data = vectors.withUnsafeBufferPointer { Data(buffer: $0) }
        try data.write(to: vectorsURL, options: .atomic)
        let manifest = Manifest(modelVersion: Self.modelVersion, dimension: dimension, ids: ids)
        try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic)
        unsavedChanges = false
    }

    private func load() {
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData),
              manifest.modelVersion == Self.modelVersion,
              manifest.dimension == dimension,
              let data = try? Data(contentsOf: vectorsURL) else {
            return
        }
        let stride = dimension * MemoryLayout<Float>.size
        let usable = min(manifest.ids.count, data.count / stride)
        ids = Array(manifest.ids.prefix(usable))
        vectors = data.prefix(usable * stride).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        rowByID = [:]
        rowByID.reserveCapacity(ids.count)
        for (row, id) in ids.enumerated() { rowByID[id] = row }
    }
}
