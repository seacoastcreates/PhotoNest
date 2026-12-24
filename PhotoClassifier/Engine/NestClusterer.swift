import Foundation
import Accelerate

/// Groups photo embeddings into nests without being told how many nests to make.
///
/// The approach is the one used for discovering cell types in biology (PhenoGraph):
///   1. find each photo's nearest neighbours by cosine similarity,
///   2. connect photos that share neighbours (Jaccard overlap of neighbour sets),
///   3. let communities emerge from that graph with Louvain modularity optimisation.
///
/// The number of nests is whatever the library's own structure supports. Photos that
/// end up in a group too small to be worth a nest are returned as loose (-1).
enum NestClusterer {

    struct Options {
        /// Neighbours considered per photo. Higher values give broader nests.
        var neighbors = 12
        /// Louvain resolution. 1.0 is standard modularity; higher splits more finely.
        var resolution = 1.0
        /// Groups smaller than this are left loose instead of becoming a nest.
        var minimumNestSize = 6
        /// Groups whose average photos are at least this similar (cosine of centroids)
        /// are the same subject split in two, and are merged back together.
        var mergeSimilarity: Float = 0.90
        /// A nest's photos must on average be at least this similar to its centroid.
        /// Lower than that and the group is a grab bag of leftovers, so it stays loose.
        var minimumCohesion: Float = 0.78
        /// Nests that get the same name and are at least this similar become one nest.
        var sameNameMergeSimilarity: Float = 0.75
        /// How many times a grab bag is re-clustered to pull real subjects out of it.
        var splitDepth = 3
        /// Each re-clustering is this much finer than the last.
        var splitResolutionStep = 2.0
    }

    static let loose = -1

    /// - Parameters:
    ///   - vectors: row-major `count x dimension` matrix of unit-length embeddings.
    /// - Returns: one label per row. Labels are 0..<nestCount ordered largest nest first,
    ///   or `loose` for photos that did not join a nest.
    static func cluster(vectors: [Float], count: Int, dimension: Int,
                        options: Options = Options(),
                        isCancelled: () -> Bool = { false }) -> [Int] {
        precondition(vectors.count == count * dimension, "vector buffer has the wrong size")
        guard count > 0 else { return [] }
        guard count >= max(options.minimumNestSize, 2) else {
            return [Int](repeating: loose, count: count)
        }

        let k = min(options.neighbors, count - 1)
        let neighbors = nearestNeighbors(vectors: vectors, count: count, dimension: dimension, k: k,
                                         isCancelled: isCancelled)
        if isCancelled() { return [Int](repeating: loose, count: count) }

        let graph = sharedNeighborGraph(neighbors: neighbors, count: count, k: k)
        var communities = louvain(graph: graph, resolution: options.resolution, isCancelled: isCancelled)
        communities = mergeSimilar(communities, vectors: vectors, dimension: dimension,
                                   threshold: options.mergeSimilarity)
        communities = splitIncoherent(communities, vectors: vectors, dimension: dimension,
                                      options: options, isCancelled: isCancelled)
        // Pieces split out of different grab bags can be the same subject.
        communities = mergeSimilar(communities, vectors: vectors, dimension: dimension,
                                   threshold: options.mergeSimilarity)
        communities = dissolveIncoherent(communities, vectors: vectors, dimension: dimension,
                                         minimumCohesion: options.minimumCohesion)
        return relabel(communities, minimumSize: options.minimumNestSize)
    }

    // MARK: - Nearest neighbours

    /// Exact k-nearest neighbours by cosine similarity. Returns `count * k` indices,
    /// each row sorted ascending by index (ready for set intersection).
    static func nearestNeighbors(vectors: [Float], count: Int, dimension: Int, k: Int,
                                 isCancelled: () -> Bool = { false }) -> [Int32] {
        var result = [Int32](repeating: 0, count: count * k)
        guard k > 0 else { return result }

        // Transposed copy so each block of similarities is a single matrix multiply.
        var transposed = [Float](repeating: 0, count: vectors.count)
        vDSP_mtrans(vectors, 1, &transposed, 1, vDSP_Length(dimension), vDSP_Length(count))

        let blockRows = max(1, min(count, 4_000_000 / count))
        var similarities = [Float](repeating: 0, count: blockRows * count)
        var bestScore = [Float](repeating: 0, count: k)
        var bestIndex = [Int32](repeating: 0, count: k)

        var start = 0
        while start < count {
            if isCancelled() { break }
            let rows = min(blockRows, count - start)
            vectors.withUnsafeBufferPointer { v in
                vDSP_mmul(v.baseAddress! + start * dimension, 1, transposed, 1, &similarities, 1,
                          vDSP_Length(rows), vDSP_Length(count), vDSP_Length(dimension))
            }

            similarities.withUnsafeBufferPointer { sims in
                for r in 0..<rows {
                    let me = start + r
                    let row = sims.baseAddress! + r * count
                    var filled = 0
                    var worst = -Float.infinity
                    for j in 0..<count where j != me {
                        let s = row[j]
                        if filled == k && s <= worst { continue }
                        // Insert into the descending-sorted top-k buffer.
                        var pos = filled < k ? filled : k - 1
                        while pos > 0 && bestScore[pos - 1] < s {
                            bestScore[pos] = bestScore[pos - 1]
                            bestIndex[pos] = bestIndex[pos - 1]
                            pos -= 1
                        }
                        bestScore[pos] = s
                        bestIndex[pos] = Int32(j)
                        if filled < k { filled += 1 }
                        if filled == k { worst = bestScore[k - 1] }
                    }
                    let sorted = bestIndex[0..<k].sorted()
                    for (offset, index) in sorted.enumerated() {
                        result[me * k + offset] = index
                    }
                }
            }
            start += rows
        }
        return result
    }

    // MARK: - Graph

    struct Graph {
        var nodeCount: Int
        /// Adjacency lists. A self-loop appears once in its node's list.
        var edges: [[(to: Int, weight: Double)]]
    }

    /// Connects photos that are neighbours, weighted by how many neighbours they share.
    static func sharedNeighborGraph(neighbors: [Int32], count: Int, k: Int) -> Graph {
        var edges = [[(to: Int, weight: Double)]](repeating: [], count: count)
        guard k > 0 else { return Graph(nodeCount: count, edges: edges) }

        func contains(_ node: Int, _ target: Int32) -> Bool {
            var low = node * k, high = node * k + k - 1
            while low <= high {
                let mid = (low + high) / 2
                if neighbors[mid] == target { return true }
                if neighbors[mid] < target { low = mid + 1 } else { high = mid - 1 }
            }
            return false
        }

        for i in 0..<count {
            for slot in 0..<k {
                let j = Int(neighbors[i * k + slot])
                // Add each undirected edge once: from the lower index, or from the
                // higher index when the lower one does not list it back.
                if j < i && contains(j, Int32(i)) { continue }

                // Overlap of the two neighbourhoods, each including the photo itself.
                var shared = 0
                var a = i * k, b = j * k
                let aEnd = a + k, bEnd = b + k
                while a < aEnd && b < bEnd {
                    if neighbors[a] == neighbors[b] { shared += 1; a += 1; b += 1 }
                    else if neighbors[a] < neighbors[b] { a += 1 } else { b += 1 }
                }
                if contains(i, Int32(j)) { shared += 1 }
                if contains(j, Int32(i)) { shared += 1 }
                let union = 2 * (k + 1) - shared
                let weight = Double(shared) / Double(union)
                guard weight > 0 else { continue }
                edges[i].append((j, weight))
                edges[j].append((i, weight))
            }
        }
        return Graph(nodeCount: count, edges: edges)
    }

    // MARK: - Louvain

    /// Louvain community detection. Deterministic: nodes are always visited in index order.
    static func louvain(graph: Graph, resolution: Double,
                        isCancelled: () -> Bool = { false }) -> [Int] {
        var membership = Array(0..<graph.nodeCount)   // original node -> current community
        var current = graph

        while !isCancelled() {
            let (assignment, improved) = moveNodes(in: current, resolution: resolution)
            guard improved else { break }

            // Renumber communities densely and fold the graph.
            var dense = [Int: Int]()
            var mapped = [Int](repeating: 0, count: current.nodeCount)
            for node in 0..<current.nodeCount {
                let community = assignment[node]
                if let id = dense[community] {
                    mapped[node] = id
                } else {
                    let id = dense.count
                    dense[community] = id
                    mapped[node] = id
                }
            }
            for i in 0..<membership.count { membership[i] = mapped[membership[i]] }
            if dense.count == current.nodeCount { break }
            current = aggregate(current, mapping: mapped, communityCount: dense.count)
        }
        return membership
    }

    private static func moveNodes(in graph: Graph, resolution: Double) -> (assignment: [Int], improved: Bool) {
        let n = graph.nodeCount
        var community = Array(0..<n)
        var degree = [Double](repeating: 0, count: n)
        for node in 0..<n {
            for edge in graph.edges[node] {
                degree[node] += edge.to == node ? 2 * edge.weight : edge.weight
            }
        }
        let totalWeight = degree.reduce(0, +)           // 2m
        guard totalWeight > 0 else { return (community, false) }

        var communityDegree = degree
        var weightTo = [Double](repeating: 0, count: n)
        var touched = [Int]()
        var improved = false

        for _ in 0..<50 {
            var moves = 0
            for node in 0..<n {
                let home = community[node]
                touched.removeAll(keepingCapacity: true)
                for edge in graph.edges[node] where edge.to != node {
                    let c = community[edge.to]
                    if weightTo[c] == 0 { touched.append(c) }
                    weightTo[c] += edge.weight
                }

                communityDegree[home] -= degree[node]
                let scale = resolution * degree[node] / totalWeight
                var best = home
                var bestGain = weightTo[home] - scale * communityDegree[home]
                for c in touched where c != home {
                    let gain = weightTo[c] - scale * communityDegree[c]
                    if gain > bestGain + 1e-12 || (abs(gain - bestGain) <= 1e-12 && c < best && best != home) {
                        best = c
                        bestGain = gain
                    }
                }
                communityDegree[best] += degree[node]
                if best != home {
                    community[node] = best
                    moves += 1
                }
                for c in touched { weightTo[c] = 0 }
            }
            if moves == 0 { break }
            improved = true
        }
        return (community, improved)
    }

    private static func aggregate(_ graph: Graph, mapping: [Int], communityCount: Int) -> Graph {
        var folded = [[Int: Double]](repeating: [:], count: communityCount)
        for node in 0..<graph.nodeCount {
            let a = mapping[node]
            for edge in graph.edges[node] {
                let b = mapping[edge.to]
                if a == b {
                    // Internal edges are seen from both ends; a self-loop only once.
                    folded[a][a, default: 0] += edge.to == node ? edge.weight : edge.weight / 2
                } else {
                    folded[a][b, default: 0] += edge.weight
                }
            }
        }
        let edges = folded.map { row in
            row.sorted { $0.key < $1.key }.map { (to: $0.key, weight: $0.value) }
        }
        return Graph(nodeCount: communityCount, edges: edges)
    }

    // MARK: - Merging

    /// Repeatedly joins the two most similar groups until no pair clears the threshold.
    /// Louvain tends to cut one large, uniform subject into arbitrary pieces; their
    /// centroids are then nearly identical, which is what this looks for.
    static func mergeSimilar(_ communities: [Int], vectors: [Float], dimension: Int,
                             threshold: Float) -> [Int] {
        var dense = [Int: Int]()
        var group = communities.map { community -> Int in
            if let id = dense[community] { return id }
            dense[community] = dense.count
            return dense.count - 1
        }
        let groupCount = dense.count
        guard groupCount > 1, threshold < 1 else { return group }

        // Sum of member vectors per group; cosine between sums equals cosine between centroids.
        var sums = [Float](repeating: 0, count: groupCount * dimension)
        vectors.withUnsafeBufferPointer { v in
            sums.withUnsafeMutableBufferPointer { s in
                for (row, g) in group.enumerated() {
                    vDSP_vadd(s.baseAddress! + g * dimension, 1, v.baseAddress! + row * dimension, 1,
                              s.baseAddress! + g * dimension, 1, vDSP_Length(dimension))
                }
            }
        }
        func cosine(_ a: Int, _ b: Int) -> Float {
            var dot: Float = 0, aa: Float = 0, bb: Float = 0
            sums.withUnsafeBufferPointer { s in
                vDSP_dotpr(s.baseAddress! + a * dimension, 1, s.baseAddress! + b * dimension, 1, &dot, vDSP_Length(dimension))
                vDSP_svesq(s.baseAddress! + a * dimension, 1, &aa, vDSP_Length(dimension))
                vDSP_svesq(s.baseAddress! + b * dimension, 1, &bb, vDSP_Length(dimension))
            }
            let norm = (aa * bb).squareRoot()
            return norm > 0 ? dot / norm : 0
        }

        var alive = [Bool](repeating: true, count: groupCount)
        var parent = Array(0..<groupCount)
        var similarity = [Float](repeating: -1, count: groupCount * groupCount)
        for a in 0..<groupCount {
            for b in (a + 1)..<max(groupCount, a + 1) {
                similarity[a * groupCount + b] = cosine(a, b)
            }
        }

        while true {
            var best = threshold
            var pair: (Int, Int)?
            for a in 0..<groupCount where alive[a] {
                for b in (a + 1)..<max(groupCount, a + 1) where alive[b] {
                    let s = similarity[a * groupCount + b]
                    if s >= best { best = s; pair = (a, b) }
                }
            }
            guard let (keep, drop) = pair else { break }
            alive[drop] = false
            parent[drop] = keep
            sums.withUnsafeMutableBufferPointer { s in
                vDSP_vadd(s.baseAddress! + keep * dimension, 1, s.baseAddress! + drop * dimension, 1,
                          s.baseAddress! + keep * dimension, 1, vDSP_Length(dimension))
            }
            for other in 0..<groupCount where alive[other] && other != keep {
                let a = min(keep, other), b = max(keep, other)
                similarity[a * groupCount + b] = cosine(a, b)
            }
        }

        func root(_ g: Int) -> Int {
            var g = g
            while parent[g] != g { g = parent[g] }
            return g
        }
        for index in group.indices { group[index] = root(group[index]) }
        return group
    }

    /// Marks groups whose members do not resemble each other as loose (-1).
    /// Mean similarity of a group's photos to its centroid (1 = identical photos).
    static func cohesion(of rows: [Int], vectors: [Float], dimension: Int) -> Float {
        guard !rows.isEmpty else { return 0 }
        var centroid = [Float](repeating: 0, count: dimension)
        vectors.withUnsafeBufferPointer { v in
            for row in rows {
                vDSP_vadd(centroid, 1, v.baseAddress! + row * dimension, 1, &centroid, 1, vDSP_Length(dimension))
            }
        }
        var squared: Float = 0
        vDSP_svesq(centroid, 1, &squared, vDSP_Length(dimension))
        return squared.squareRoot() / Float(rows.count)
    }

    /// A loose group is usually several real subjects lumped together. Cluster it again on
    /// its own, more finely each time, and keep the pieces that hold together.
    static func splitIncoherent(_ communities: [Int], vectors: [Float], dimension: Int,
                                options: Options, isCancelled: () -> Bool = { false }) -> [Int] {
        guard options.minimumCohesion > 0, options.splitDepth > 0 else { return communities }
        var rowsByGroup = [Int: [Int]]()
        for (row, community) in communities.enumerated() where community >= 0 {
            rowsByGroup[community, default: []].append(row)
        }
        var result = communities
        var nextLabel = (communities.max() ?? -1) + 1

        func split(_ rows: [Int], depth: Int) {
            if isCancelled() { return }
            let count = rows.count
            var subset = [Float](repeating: 0, count: count * dimension)
            vectors.withUnsafeBufferPointer { v in
                subset.withUnsafeMutableBufferPointer { s in
                    for (index, row) in rows.enumerated() {
                        (s.baseAddress! + index * dimension).update(from: v.baseAddress! + row * dimension, count: dimension)
                    }
                }
            }
            let k = min(options.neighbors, count - 1)
            let neighbors = nearestNeighbors(vectors: subset, count: count, dimension: dimension, k: k,
                                             isCancelled: isCancelled)
            let graph = sharedNeighborGraph(neighbors: neighbors, count: count, k: k)
            let resolution = options.resolution * pow(options.splitResolutionStep, Double(depth))
            let parts = louvain(graph: graph, resolution: resolution, isCancelled: isCancelled)

            var members = [Int: [Int]]()
            for (index, part) in parts.enumerated() { members[part, default: []].append(rows[index]) }
            for part in members.keys.sorted() {
                let piece = members[part]!
                if piece.count < options.minimumNestSize {
                    for row in piece { result[row] = loose }
                } else if cohesion(of: piece, vectors: vectors, dimension: dimension) >= options.minimumCohesion {
                    for row in piece { result[row] = nextLabel }
                    nextLabel += 1
                } else if depth < options.splitDepth, piece.count < count, piece.count >= 2 * options.minimumNestSize {
                    split(piece, depth: depth + 1)
                } else if depth < options.splitDepth, members.count == 1, piece.count >= 2 * options.minimumNestSize {
                    // Did not split at this fineness: try once more, finer.
                    split(piece, depth: depth + 1)
                } else {
                    for row in piece { result[row] = loose }
                }
            }
        }

        for community in rowsByGroup.keys.sorted() {
            let rows = rowsByGroup[community]!
            guard rows.count >= 2 * options.minimumNestSize,
                  cohesion(of: rows, vectors: vectors, dimension: dimension) < options.minimumCohesion else { continue }
            split(rows, depth: 1)
        }
        return result
    }

    static func dissolveIncoherent(_ communities: [Int], vectors: [Float], dimension: Int,
                                   minimumCohesion: Float) -> [Int] {
        guard minimumCohesion > 0 else { return communities }
        var rowsByGroup = [Int: [Int]]()
        for (row, community) in communities.enumerated() where community >= 0 {
            rowsByGroup[community, default: []].append(row)
        }
        var result = communities
        vectors.withUnsafeBufferPointer { v in
            for (_, rows) in rowsByGroup where rows.count > 1 {
                var centroid = [Float](repeating: 0, count: dimension)
                for row in rows {
                    vDSP_vadd(centroid, 1, v.baseAddress! + row * dimension, 1, &centroid, 1, vDSP_Length(dimension))
                }
                var squared: Float = 0
                vDSP_svesq(centroid, 1, &squared, vDSP_Length(dimension))
                // Mean cosine to the unit centroid is |sum| / count for unit-length members.
                let cohesion = squared.squareRoot() / Float(rows.count)
                if cohesion < minimumCohesion {
                    for row in rows { result[row] = loose }
                }
            }
        }
        return result
    }

    // MARK: - Labels

    /// Orders nests largest first and marks undersized groups as loose.
    static func relabel(_ communities: [Int], minimumSize: Int) -> [Int] {
        var sizes = [Int: Int]()
        var firstSeen = [Int: Int]()
        for (index, community) in communities.enumerated() where community >= 0 {
            sizes[community, default: 0] += 1
            if firstSeen[community] == nil { firstSeen[community] = index }
        }
        let kept = sizes.filter { $0.value >= minimumSize }.keys.sorted {
            sizes[$0]! != sizes[$1]! ? sizes[$0]! > sizes[$1]! : firstSeen[$0]! < firstSeen[$1]!
        }
        var label = [Int: Int]()
        for (rank, community) in kept.enumerated() { label[community] = rank }
        return communities.map { label[$0] ?? loose }
    }
}
