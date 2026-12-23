import Foundation
import Photos
import UIKit
import os

private let log = Logger(subsystem: "com.ThirtySixDunes.PhotoNester", category: "nesting")

/// Lets the main thread ask long-running work to wind down.
final class StopSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var requested = false

    var isRequested: Bool {
        lock.lock(); defer { lock.unlock() }
        return requested
    }

    func request() {
        lock.lock(); defer { lock.unlock() }
        requested = true
    }
}

/// The photos currently in the library, newest first.
struct LibraryListing {
    var assets: PHFetchResult<PHAsset>
    var ids: [String]
    var dates: [Date?]
    /// False when a date range leaves part of the library out.
    var isWholeLibrary = true
}

/// Does the heavy lifting off the main thread: reading the library, embedding photos
/// and forming nests. Only one operation runs at a time (the engine guarantees that).
final class NestWorker: @unchecked Sendable {
    let store: EmbeddingStore
    private let vocabulary: NestVocabulary?
    private var embedder: ImageEmbedder?
    /// Photos that could not be read this session, so they are not retried in a loop.
    private var unreadable = Set<String>()

    private let batchSize = 16
    private let saveInterval = 20      // batches between cache saves

    init(directory: URL) {
        store = EmbeddingStore(directory: directory, dimension: ImageEmbedder.dimension)
        vocabulary = NestVocabulary.bundled()
    }

    private static func fetchOptions(for scope: PhotoScope) -> PHFetchOptions {
        let options = PHFetchOptions()
        if let bounds = scope.bounds {
            options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                            bounds.from as NSDate, bounds.to as NSDate)
        }
        return options
    }

    /// How many photos the scope covers, without listing them.
    static func photoCount(in scope: PhotoScope) -> Int {
        PHAsset.fetchAssets(with: .image, options: fetchOptions(for: scope)).count
    }

    func listLibrary(scope: PhotoScope) -> LibraryListing {
        let options = Self.fetchOptions(for: scope)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        var ids = [String]()
        var dates = [Date?]()
        ids.reserveCapacity(assets.count)
        dates.reserveCapacity(assets.count)
        assets.enumerateObjects { asset, _, _ in
            ids.append(asset.localIdentifier)
            dates.append(asset.creationDate)
        }
        return LibraryListing(assets: assets, ids: ids, dates: dates, isWholeLibrary: !scope.usesDateRange)
    }

    /// How many of the listed photos still need analyzing.
    func pendingCount(in listing: LibraryListing) -> Int {
        listing.ids.reduce(0) { $0 + (store.contains($1) || unreadable.contains($1) ? 0 : 1) }
    }

    /// Embeds every photo that is not in the cache yet. Safe to stop at any point:
    /// finished photos are kept, and the next call picks up where this one left off.
    func scan(_ listing: LibraryListing, stop: StopSignal,
              progress: @escaping (_ done: Int, _ total: Int) -> Void) throws {
        let pending = listing.ids.indices.filter {
            !store.contains(listing.ids[$0]) && !unreadable.contains(listing.ids[$0])
        }
        let total = listing.ids.count
        var done = total - pending.count
        log.notice("scan: \(total) photos in library, \(pending.count) to analyze")
        progress(done, total)
        guard !pending.isEmpty else { return }

        if embedder == nil { embedder = try ImageEmbedder() }
        guard let embedder else { return }
        let imageManager = PHImageManager.default()

        var batchesSinceSave = 0
        var start = 0
        while start < pending.count && !stop.isRequested {
            let batch = Array(pending[start..<min(start + batchSize, pending.count)])
            try autoreleasepool {
                // Decoding is the bottleneck, so load the batch's images in parallel.
                var images = [CGImage?](repeating: nil, count: batch.count)
                let lock = NSLock()
                DispatchQueue.concurrentPerform(iterations: batch.count) { slot in
                    let image = Self.loadImage(listing.assets.object(at: batch[slot]), manager: imageManager)
                    lock.lock()
                    images[slot] = image
                    lock.unlock()
                }

                let loaded = images.enumerated().compactMap { slot, image in image.map { (slot, $0) } }
                let vectors = try embedder.embed(loaded.map(\.1))
                var embedded = Set<Int>()
                for ((slot, _), vector) in zip(loaded, vectors) {
                    guard let vector else { continue }
                    store.insert(id: listing.ids[batch[slot]], vector: vector)
                    embedded.insert(slot)
                }
                for slot in batch.indices where !embedded.contains(slot) {
                    unreadable.insert(listing.ids[batch[slot]])
                }
                if embedded.count < batch.count {
                    log.notice("batch of \(batch.count): \(loaded.count) loaded, \(embedded.count) embedded")
                }
            }
            done += batch.count
            start += batch.count
            progress(done, total)

            batchesSinceSave += 1
            if batchesSinceSave >= saveInterval {
                try store.save()
                batchesSinceSave = 0
            }
        }
        try store.save()
    }

    /// True when the snapshot is out of step with the library: photos were scanned that
    /// are not placed anywhere yet, or placed photos have since been deleted.
    func needsNesting(_ snapshot: NestSnapshot, listing: LibraryListing) -> Bool {
        if snapshot.nests.isEmpty { return listing.ids.contains(where: store.contains) }
        let known = snapshot.knownAssetIDs
        var present = 0
        for id in listing.ids {
            if known.contains(id) { present += 1 } else if store.contains(id) { return true }
        }
        return present < known.count
    }

    /// Produces the next snapshot from the current one and whatever has been scanned.
    ///
    /// With no nests yet (or when rebuilding) everything is clustered from scratch.
    /// Otherwise existing nests are kept as they are and only unplaced photos are considered.
    func nest(_ snapshot: NestSnapshot, listing: LibraryListing, rebuild: Bool,
              stop: StopSignal) -> NestSnapshot {
        var snapshot = snapshot
        let existing = Set(listing.ids)
        snapshot.prune(keeping: existing)
        // With a date range, photos outside it are still in the library: keep their analysis
        // so widening the range later costs nothing.
        if listing.isWholeLibrary {
            store.prune(keeping: existing)
            try? store.save()
        }

        let dimension = store.dimension
        let dismissed = Set(snapshot.dismissedAssetIDs)
        let cancelled = { stop.isRequested }

        if rebuild || snapshot.nests.isEmpty {
            var photos = PhotoSet(dimension: dimension)
            for (id, date) in zip(listing.ids, listing.dates) where !dismissed.contains(id) {
                if let vector = store.vector(for: id) { photos.append(id: id, date: date, vector: vector) }
            }
            let built = NestBuilder.build(photos: photos, vocabulary: vocabulary, isCancelled: cancelled)
            if stop.isRequested { return snapshot }
            snapshot.nests = NestBuilder.carryOver(from: snapshot.nests, to: built.nests)
            snapshot.looseAssetIDs = built.loose
        } else {
            var placed = Set<String>()
            for nest in snapshot.nests { placed.formUnion(nest.assetIDs) }

            var nested = PhotoSet(dimension: dimension)
            var candidates = PhotoSet(dimension: dimension)
            for (id, date) in zip(listing.ids, listing.dates) {
                guard let vector = store.vector(for: id) else { continue }
                if placed.contains(id) {
                    nested.append(id: id, date: date, vector: vector)
                } else if !dismissed.contains(id) {
                    candidates.append(id: id, date: date, vector: vector)
                }
            }
            let extended = NestBuilder.extend(nests: snapshot.nests, nested: nested, candidates: candidates,
                                              vocabulary: vocabulary, isCancelled: cancelled)
            if stop.isRequested { return snapshot }
            snapshot.nests = extended.nests
            snapshot.looseAssetIDs = extended.loose
        }
        snapshot.updatedAt = Date()
        return snapshot
    }

    func forgetEverything() {
        store.removeAll()
        try? store.save()
        unreadable.removeAll()
    }

    // MARK: - Image loading

    private static func loadImage(_ asset: PHAsset, manager: PHImageManager) -> CGImage? {
        let options = PHImageRequestOptions()
        options.isSynchronous = true
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false

        // A little larger than the model input, so the centre crop stays sharp.
        let target = CGSize(width: 288, height: 288)
        var image: UIImage?
        manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFill, options: options) { result, _ in
            image = result
        }
        if image == nil {
            // Not on the device: fetch a small rendition from iCloud.
            options.isNetworkAccessAllowed = true
            manager.requestImage(for: asset, targetSize: target, contentMode: .aspectFill, options: options) { result, _ in
                image = result
            }
        }
        return image.flatMap(uprightCGImage)
    }

    private static func uprightCGImage(_ image: UIImage) -> CGImage? {
        if image.imageOrientation == .up { return image.cgImage }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }
}
