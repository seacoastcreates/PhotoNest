import Foundation
import Accelerate

/// A batch of photos with their embeddings, in matching order.
struct PhotoSet {
    var ids: [String] = []
    var dates: [Date?] = []
    /// Row-major `ids.count x dimension`, unit-length rows.
    var vectors: [Float] = []
    var dimension: Int

    var count: Int { ids.count }

    mutating func append(id: String, date: Date?, vector: ArraySlice<Float>) {
        ids.append(id)
        dates.append(date)
        vectors.append(contentsOf: vector)
    }
}

/// Turns embeddings into named nests, and folds new photos into nests that already exist.
enum NestBuilder {

    struct Result {
        var nests: [Nest]
        var loose: [String]
    }

    // MARK: - Building from scratch

    /// Two nests that would get the same name and look alike read as one subject to a person
    /// ("Kids" indoors and "Kids" outdoors), so they are joined.
    static func mergeSameNamed(_ labels: [Int], photos: PhotoSet, vocabulary: NestVocabulary,
                               threshold: Float) -> [Int] {
        var labels = labels
        let dimension = photos.dimension
        for _ in 0..<3 {
            let nestCount = (labels.max() ?? -1) + 1
            guard nestCount > 1 else { break }
            let namings = NestNamer.nameNests(vectors: photos.vectors, count: photos.count, dimension: dimension,
                                              labels: labels, nestCount: nestCount, vocabulary: vocabulary)
            var centroids = [[Float]](repeating: [Float](repeating: 0, count: dimension), count: nestCount)
            photos.vectors.withUnsafeBufferPointer { v in
                for (row, label) in labels.enumerated() where label >= 0 {
                    vDSP_vadd(centroids[label], 1, v.baseAddress! + row * dimension, 1,
                              &centroids[label], 1, vDSP_Length(dimension))
                }
            }
            for index in 0..<nestCount {
                var squared: Float = 0
                vDSP_svesq(centroids[index], 1, &squared, vDSP_Length(dimension))
                var scale = squared > 0 ? 1 / squared.squareRoot() : 0
                vDSP_vsmul(centroids[index], 1, &scale, &centroids[index], 1, vDSP_Length(dimension))
            }

            var target = Array(0..<nestCount)
            func root(_ index: Int) -> Int {
                var index = index
                while target[index] != index { index = target[index] }
                return index
            }
            var merged = false
            for a in 0..<nestCount {
                guard let nameA = namings[a].suggestions.first else { continue }
                for b in (a + 1)..<nestCount where namings[b].suggestions.first == nameA {
                    var similarity: Float = 0
                    vDSP_dotpr(centroids[a], 1, centroids[b], 1, &similarity, vDSP_Length(dimension))
                    if similarity >= threshold, root(a) != root(b) {
                        target[root(b)] = root(a)
                        merged = true
                    }
                }
            }
            guard merged else { break }
            var dense = [Int: Int]()
            labels = labels.map { label in
                guard label >= 0 else { return label }
                let r = root(label)
                if let existing = dense[r] { return existing }
                dense[r] = dense.count
                return dense[r]!
            }
        }
        return labels
    }

    static func build(photos: PhotoSet, vocabulary: NestVocabulary?,
                      reservedTitles: Set<String> = [],
                      options: NestClusterer.Options = NestClusterer.Options(),
                      isCancelled: () -> Bool = { false }) -> Result {
        var labels = NestClusterer.cluster(vectors: photos.vectors, count: photos.count,
                                           dimension: photos.dimension, options: options,
                                           isCancelled: isCancelled)
        if let vocabulary, vocabulary.dimension == photos.dimension {
            labels = mergeSameNamed(labels, photos: photos, vocabulary: vocabulary,
                                    threshold: options.sameNameMergeSimilarity)
        }
        let nestCount = (labels.max() ?? -1) + 1
        var members = [[Int]](repeating: [], count: nestCount)
        var loose = [String]()
        for (row, label) in labels.enumerated() {
            if label >= 0 { members[label].append(row) } else { loose.append(photos.ids[row]) }
        }

        var namings = [NestNamer.Naming]()
        if let vocabulary, vocabulary.dimension == photos.dimension {
            namings = NestNamer.nameNests(vectors: photos.vectors, count: photos.count,
                                          dimension: photos.dimension, labels: labels,
                                          nestCount: nestCount, vocabulary: vocabulary,
                                          reserved: reservedTitles)
        }

        var used = reservedTitles
        for naming in namings where !naming.needsQualifier { used.insert(naming.title) }

        var nests = [Nest]()
        for (index, rows) in members.enumerated() {
            let sorted = rows.sorted { newerFirst(photos.dates[$0], photos.dates[$1], $0, $1) }
            let dated = rows.compactMap { photos.dates[$0] }
            let naming = index < namings.count ? namings[index] : nil

            var title = naming?.title ?? "Nest"
            if naming == nil || naming?.needsQualifier == true {
                title = uniqueTitle(base: title, dates: dated, used: used)
            }
            used.insert(title)

            nests.append(Nest(title: title,
                              suggestions: naming?.suggestions ?? [],
                              assetIDs: sorted.map { photos.ids[$0] },
                              coverAssetID: representative(of: rows, in: photos).map { photos.ids[$0] },
                              startDate: dated.min(),
                              endDate: dated.max()))
        }
        return Result(nests: nests, loose: loose)
    }

    // MARK: - Growing existing nests

    struct ExtendOptions {
        /// How many already-nested photos vote on where a new photo belongs.
        var voters = 10
        /// Share of those votes one nest needs to claim the photo.
        var requiredAgreement = 0.6
        /// The winning voters must on average be at least this similar to the photo.
        var minimumSimilarity: Float = 0.72
    }

    /// Places new photos into the nests they clearly belong to. Photos that fit nowhere
    /// are clustered among themselves, so new subjects become new nests.
    ///
    /// - Parameters:
    ///   - nests: current nests. Their identity, titles and order are preserved.
    ///   - nested: embeddings for photos already in `nests` (missing ones are simply not voters).
    ///   - candidates: photos not yet placed (new arrivals plus previously loose photos).
    static func extend(nests: [Nest], nested: PhotoSet, candidates: PhotoSet,
                       vocabulary: NestVocabulary?,
                       options: ExtendOptions = ExtendOptions(),
                       clustering: NestClusterer.Options = NestClusterer.Options(),
                       isCancelled: () -> Bool = { false }) -> Result {
        var nests = nests
        guard candidates.count > 0 else { return Result(nests: nests, loose: []) }
        let dimension = candidates.dimension

        var owner = [String: Int]()
        for (index, nest) in nests.enumerated() {
            for id in nest.assetIDs { owner[id] = index }
        }
        let voterNest = nested.ids.map { owner[$0] ?? -1 }

        var assignment = [Int](repeating: -1, count: candidates.count)
        let k = min(options.voters, nested.count)
        if k > 0 && nested.dimension == dimension {
            var transposed = [Float](repeating: 0, count: nested.vectors.count)
            vDSP_mtrans(nested.vectors, 1, &transposed, 1,
                        vDSP_Length(dimension), vDSP_Length(nested.count))
            let blockRows = max(1, min(candidates.count, 4_000_000 / nested.count))
            var similarities = [Float](repeating: 0, count: blockRows * nested.count)
            var votes = [Int: (count: Int, total: Float)]()

            var start = 0
            while start < candidates.count && !isCancelled() {
                let rows = min(blockRows, candidates.count - start)
                candidates.vectors.withUnsafeBufferPointer { v in
                    vDSP_mmul(v.baseAddress! + start * dimension, 1, transposed, 1, &similarities, 1,
                              vDSP_Length(rows), vDSP_Length(nested.count), vDSP_Length(dimension))
                }
                for r in 0..<rows {
                    let base = r * nested.count
                    // Top-k voters by similarity (small insertion buffer, no full sort).
                    var top = [Int]()
                    top.reserveCapacity(k + 1)
                    for j in 0..<nested.count {
                        let s = similarities[base + j]
                        if top.count == k && s <= similarities[base + top[k - 1]] { continue }
                        var pos = top.count
                        while pos > 0 && similarities[base + top[pos - 1]] < s { pos -= 1 }
                        top.insert(j, at: pos)
                        if top.count > k { top.removeLast() }
                    }
                    votes.removeAll(keepingCapacity: true)
                    for j in top where voterNest[j] >= 0 {
                        let current = votes[voterNest[j]] ?? (0, 0)
                        votes[voterNest[j]] = (current.count + 1, current.total + similarities[base + j])
                    }
                    guard let winner = votes.max(by: { $0.value.count != $1.value.count
                        ? $0.value.count < $1.value.count : $0.key > $1.key }) else { continue }
                    let agreement = Double(winner.value.count) / Double(k)
                    let similarity = winner.value.total / Float(winner.value.count)
                    if agreement >= options.requiredAgreement && similarity >= options.minimumSimilarity {
                        assignment[start + r] = winner.key
                    }
                }
                start += rows
            }
        }

        // Fold the placed photos into their nests.
        var dateByID = [String: Date]()
        for (id, date) in zip(nested.ids, nested.dates) { if let date { dateByID[id] = date } }
        for (id, date) in zip(candidates.ids, candidates.dates) { if let date { dateByID[id] = date } }

        var touched = Set<Int>()
        var leftovers = PhotoSet(dimension: dimension)
        for row in 0..<candidates.count {
            let nest = assignment[row]
            if nest >= 0 {
                nests[nest].assetIDs.append(candidates.ids[row])
                touched.insert(nest)
            } else {
                leftovers.append(id: candidates.ids[row], date: candidates.dates[row],
                                 vector: candidates.vectors[(row * dimension)..<((row + 1) * dimension)])
            }
        }
        for index in touched {
            let ids = nests[index].assetIDs
            let order = ids.indices.sorted { newerFirst(dateByID[ids[$0]], dateByID[ids[$1]], $0, $1) }
            nests[index].assetIDs = order.map { ids[$0] }
            let dated = ids.compactMap { dateByID[$0] }
            if let earliest = dated.min() {
                nests[index].startDate = min(nests[index].startDate ?? earliest, earliest)
            }
            if let latest = dated.max() {
                nests[index].endDate = max(nests[index].endDate ?? latest, latest)
            }
        }

        // Whatever fits nowhere may form nests of its own.
        guard leftovers.count > 0, !isCancelled() else {
            return Result(nests: nests, loose: leftovers.ids)
        }
        let fresh = build(photos: leftovers, vocabulary: vocabulary,
                          reservedTitles: Set(nests.map(\.title)),
                          options: clustering, isCancelled: isCancelled)
        return Result(nests: nests + fresh.nests, loose: fresh.loose)
    }

    // MARK: - Carrying identity across a rebuild

    /// After a full rebuild, hands each new nest the identity (custom name, saved album,
    /// hidden flag) of the old nest it overlaps most, when the overlap is substantial.
    static func carryOver(from old: [Nest], to new: [Nest], minimumOverlap: Double = 0.4) -> [Nest] {
        guard !old.isEmpty else { return new }
        var owner = [String: Int]()
        for (index, nest) in old.enumerated() {
            for id in nest.assetIDs { owner[id] = index }
        }

        var pairs = [(overlap: Double, new: Int, old: Int)]()
        for (newIndex, nest) in new.enumerated() {
            var shared = [Int: Int]()
            for id in nest.assetIDs {
                if let oldIndex = owner[id] { shared[oldIndex, default: 0] += 1 }
            }
            for (oldIndex, count) in shared {
                let union = nest.assetIDs.count + old[oldIndex].assetIDs.count - count
                let overlap = Double(count) / Double(max(union, 1))
                if overlap >= minimumOverlap { pairs.append((overlap, newIndex, oldIndex)) }
            }
        }
        pairs.sort { $0.overlap != $1.overlap ? $0.overlap > $1.overlap : $0.new < $1.new }

        var result = new
        var claimedNew = Set<Int>(), claimedOld = Set<Int>()
        for pair in pairs where !claimedNew.contains(pair.new) && !claimedOld.contains(pair.old) {
            claimedNew.insert(pair.new)
            claimedOld.insert(pair.old)
            let previous = old[pair.old]
            result[pair.new].id = previous.id
            result[pair.new].albumIdentifier = previous.albumIdentifier
            result[pair.new].isHidden = previous.isHidden
            if previous.hasCustomTitle {
                result[pair.new].title = previous.title
                result[pair.new].hasCustomTitle = true
            }
        }
        return result
    }

    // MARK: - Helpers

    /// The photo closest to the middle of the group: a fair cover image.
    static func representative(of rows: [Int], in photos: PhotoSet) -> Int? {
        guard !rows.isEmpty else { return nil }
        let dimension = photos.dimension
        var centroid = [Float](repeating: 0, count: dimension)
        photos.vectors.withUnsafeBufferPointer { v in
            for row in rows {
                vDSP_vadd(centroid, 1, v.baseAddress! + row * dimension, 1, &centroid, 1, vDSP_Length(dimension))
            }
        }
        var best = rows[0]
        var bestScore = -Float.infinity
        photos.vectors.withUnsafeBufferPointer { v in
            for row in rows {
                var score: Float = 0
                vDSP_dotpr(centroid, 1, v.baseAddress! + row * dimension, 1, &score, vDSP_Length(dimension))
                if score > bestScore { bestScore = score; best = row }
            }
        }
        return best
    }

    /// "Dogs · Mar 2026" style title for a nest whose plain name is already taken.
    static func uniqueTitle(base: String, dates: [Date], used: Set<String>) -> String {
        if !used.contains(base) { return base }
        if !dates.isEmpty {
            let middle = dates.sorted()[dates.count / 2]
            let formatter = DateFormatter()
            formatter.locale = Locale.current
            formatter.setLocalizedDateFormatFromTemplate("MMM yyyy")
            let dated = "\(base) · \(formatter.string(from: middle))"
            if !used.contains(dated) { return dated }
        }
        var n = 2
        while used.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    private static func newerFirst(_ a: Date?, _ b: Date?, _ ai: Int, _ bi: Int) -> Bool {
        switch (a, b) {
        case let (a?, b?) where a != b: return a > b
        case (_?, nil): return true
        case (nil, _?): return false
        default: return ai < bi
        }
    }
}
