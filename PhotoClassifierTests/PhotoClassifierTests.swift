import XCTest
@testable import PhotoNest

/// Tests for the nesting engine. They use synthetic embeddings, so they need no photos.
final class NestEngineLogicTests: XCTestCase {

    private let dimension = 16

    /// Unit vectors scattered tightly around coordinate axis `axis`.
    private func blob(axis: Int, count: Int, seed: UInt64, spread: Float = 0.08) -> [Float] {
        var generator = SeededGenerator(state: seed)
        var out = [Float]()
        for _ in 0..<count {
            var v = (0..<dimension).map { _ in Float.random(in: -spread...spread, using: &generator) }
            v[axis] += 1
            let norm = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
            out.append(contentsOf: v.map { $0 / norm })
        }
        return out
    }

    private func photoSet(_ groups: [(axis: Int, count: Int)], prefix: String, seed: UInt64 = 1) -> PhotoSet {
        var set = PhotoSet(dimension: dimension)
        var day = 0.0
        for (index, group) in groups.enumerated() {
            let vectors = blob(axis: group.axis, count: group.count, seed: seed + UInt64(index))
            for i in 0..<group.count {
                set.append(id: "\(prefix)-\(group.axis)-\(i)", date: Date(timeIntervalSince1970: day * 86_400),
                           vector: vectors[(i * dimension)..<((i + 1) * dimension)])
                day += 1
            }
        }
        return set
    }

    private var vocabulary: NestVocabulary {
        // One name per axis.
        var vectors = [Float](repeating: 0, count: 4 * dimension)
        for axis in 0..<4 { vectors[axis * dimension + axis] = 1 }
        return NestVocabulary(names: ["Dogs", "Beaches", "Food", "Mountains"], vectors: vectors, dimension: dimension)
    }

    // MARK: Clustering

    func testDateRangeCoversWholeDaysInEitherOrder() throws {
        let calendar = Calendar.current
        let first = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 15)))
        let last = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 9)))

        XCTAssertNil(PhotoScope(usesDateRange: false, start: first, end: last).bounds)
        for scope in [PhotoScope(usesDateRange: true, start: first, end: last),
                      PhotoScope(usesDateRange: true, start: last, end: first)] {
            let bounds = try XCTUnwrap(scope.bounds)
            XCTAssertEqual(bounds.from, calendar.startOfDay(for: first))
            XCTAssertEqual(bounds.to, calendar.date(from: DateComponents(year: 2026, month: 3, day: 13)))
        }
    }

    func testFindsTheNumberOfGroupsOnItsOwn() {
        let photos = photoSet([(0, 60), (1, 30), (2, 8)], prefix: "a")
        let labels = NestClusterer.cluster(vectors: photos.vectors, count: photos.count, dimension: dimension)

        XCTAssertEqual(Set(labels), [0, 1, 2], "three groups in, three nests out")
        XCTAssertEqual(Set(labels[0..<60]), [0], "largest group is nest 0")
        XCTAssertEqual(Set(labels[60..<90]), [1])
        XCTAssertEqual(Set(labels[90..<98]), [2])
    }

    func testClusteringIsDeterministic() {
        let photos = photoSet([(0, 40), (1, 40), (2, 40)], prefix: "a")
        let first = NestClusterer.cluster(vectors: photos.vectors, count: photos.count, dimension: dimension)
        let second = NestClusterer.cluster(vectors: photos.vectors, count: photos.count, dimension: dimension)
        XCTAssertEqual(first, second)
    }

    func testOneUniformSubjectStaysOneNest() {
        let photos = photoSet([(0, 200)], prefix: "a")
        let labels = NestClusterer.cluster(vectors: photos.vectors, count: photos.count, dimension: dimension)
        XCTAssertEqual(Set(labels), [0], "a single subject must not be cut into several nests")
    }

    func testTinyAndEmptyInputs() {
        XCTAssertEqual(NestClusterer.cluster(vectors: [], count: 0, dimension: dimension), [])
        let two = photoSet([(0, 2)], prefix: "a")
        XCTAssertEqual(NestClusterer.cluster(vectors: two.vectors, count: 2, dimension: dimension),
                       [NestClusterer.loose, NestClusterer.loose])
    }

    func testUnrelatedPhotosStayLoose() {
        // One photo on each of 16 axes: nothing in common.
        var set = PhotoSet(dimension: dimension)
        for axis in 0..<dimension {
            var v = [Float](repeating: 0, count: dimension)
            v[axis] = 1
            set.append(id: "x\(axis)", date: nil, vector: v[...])
        }
        let labels = NestClusterer.cluster(vectors: set.vectors, count: set.count, dimension: dimension)
        XCTAssertTrue(labels.allSatisfy { $0 == NestClusterer.loose })
    }

    // MARK: Naming

    func testNestsAreNamedFromTheirContent() {
        let photos = photoSet([(2, 30), (0, 20)], prefix: "a")
        let result = NestBuilder.build(photos: photos, vocabulary: vocabulary)
        XCTAssertEqual(result.nests.map(\.title), ["Food", "Dogs"])
        XCTAssertEqual(result.nests.map(\.photoCount), [30, 20])
        XCTAssertTrue(result.loose.isEmpty)
    }

    func testTitlesAreUnique() {
        // Two nests that both look like "Dogs": the second leans toward "Beaches".
        let shares: [[Double]] = [[0.9, 0.1, 0, 0], [0.6, 0.3, 0.1, 0], [0.95, 0.02, 0.02, 0.01]]
        let namings = NestNamer.assignTitles(shares: shares, names: ["Dogs", "Beaches", "Food", "Mountains"])
        XCTAssertEqual(namings[0].title, "Dogs")
        XCTAssertEqual(namings[1].title, "Dogs · Beaches")
        XCTAssertTrue(namings[2].needsQualifier, "nothing but a date can tell this one apart")
        XCTAssertEqual(NestBuilder.uniqueTitle(base: "Dogs", dates: [], used: ["Dogs"]), "Dogs 2")
    }

    func testNestPhotosAreNewestFirstWithDateRange() {
        let photos = photoSet([(0, 10)], prefix: "a")
        let nest = NestBuilder.build(photos: photos, vocabulary: vocabulary).nests[0]
        XCTAssertEqual(nest.assetIDs.first, "a-0-9")
        XCTAssertEqual(nest.startDate, Date(timeIntervalSince1970: 0))
        XCTAssertEqual(nest.endDate, Date(timeIntervalSince1970: 9 * 86_400))
        XCTAssertNotNil(nest.coverAssetID)
    }

    // MARK: Growing

    func testNewPhotosJoinMatchingNestsAndNewSubjectsStartNests() {
        let original = photoSet([(0, 40), (1, 40)], prefix: "old")
        let built = NestBuilder.build(photos: original, vocabulary: vocabulary)
        XCTAssertEqual(built.nests.count, 2)

        // Five more dog photos, plus twelve photos of something not seen before.
        let arrivals = photoSet([(0, 5), (3, 12)], prefix: "new", seed: 50)
        let grown = NestBuilder.extend(nests: built.nests, nested: original, candidates: arrivals,
                                       vocabulary: vocabulary)

        XCTAssertEqual(grown.nests.count, 3)
        XCTAssertEqual(grown.nests[0].id, built.nests[0].id, "existing nests keep their identity")
        XCTAssertEqual(grown.nests[0].title, "Dogs")
        XCTAssertEqual(grown.nests[0].photoCount, 45)
        XCTAssertEqual(grown.nests[1].photoCount, 40, "the other nest is untouched")
        XCTAssertEqual(grown.nests[2].title, "Mountains")
        XCTAssertEqual(grown.nests[2].photoCount, 12)
        XCTAssertTrue(grown.loose.isEmpty)
    }

    func testRebuildKeepsCustomNamesAndAlbums() {
        var old = Nest(title: "Biscuit", assetIDs: (0..<10).map { "p\($0)" })
        old.hasCustomTitle = true
        old.albumIdentifier = "album-1"
        let fresh = [Nest(title: "Dogs", assetIDs: (0..<12).map { "p\($0)" }),
                     Nest(title: "Food", assetIDs: (20..<30).map { "p\($0)" })]

        let carried = NestBuilder.carryOver(from: [old], to: fresh)
        XCTAssertEqual(carried[0].title, "Biscuit")
        XCTAssertEqual(carried[0].id, old.id)
        XCTAssertEqual(carried[0].albumIdentifier, "album-1")
        XCTAssertEqual(carried[1].title, "Food")
        XCTAssertNotEqual(carried[1].id, old.id)
    }

    // MARK: Persistence

    func testEmbeddingStoreRoundTripAndPrune() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = EmbeddingStore(directory: directory, dimension: 4)
        store.insert(id: "a", vector: [1, 0, 0, 0])
        store.insert(id: "b", vector: [0, 1, 0, 0])
        store.insert(id: "a", vector: [9, 9, 9, 9])          // duplicates are ignored
        store.insert(id: "bad", vector: [1, 2])              // wrong size is ignored
        try store.save()

        let reopened = EmbeddingStore(directory: directory, dimension: 4)
        XCTAssertEqual(reopened.count, 2)
        XCTAssertEqual(Array(reopened.vector(for: "a")!), [1, 0, 0, 0])
        XCTAssertEqual(Array(reopened.vector(for: "b")!), [0, 1, 0, 0])

        reopened.prune(keeping: ["b"])
        try reopened.save()
        let pruned = EmbeddingStore(directory: directory, dimension: 4)
        XCTAssertEqual(pruned.ids, ["b"])
        XCTAssertEqual(Array(pruned.vector(for: "b")!), [0, 1, 0, 0])
    }

    func testSnapshotRoundTripAndPrune() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        var snapshot = NestSnapshot()
        snapshot.nests = [Nest(title: "Dogs", assetIDs: ["a", "b"], coverAssetID: "a"),
                          Nest(title: "Food", assetIDs: ["c"])]
        snapshot.looseAssetIDs = ["d"]
        let store = NestSnapshotStore(directory: directory)
        try store.save(snapshot)
        XCTAssertEqual(store.load(), snapshot)

        snapshot.prune(keeping: ["b", "d"])
        XCTAssertEqual(snapshot.nests.map(\.title), ["Dogs"], "a nest with no photos left is removed")
        XCTAssertEqual(snapshot.nests[0].assetIDs, ["b"])
        XCTAssertEqual(snapshot.nests[0].coverAssetID, "b", "a deleted cover falls back to another photo")
        XCTAssertEqual(snapshot.knownAssetIDs, ["b", "d"])
    }
}

/// Small deterministic generator so the synthetic data is the same on every run.
private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
