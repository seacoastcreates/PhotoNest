import Foundation
import Photos
import SwiftUI
import UIKit

/// The app's single source of truth: photo access, scan progress and the nests themselves.
@MainActor
final class NestEngine: ObservableObject {

    enum Phase: Equatable {
        case idle
        /// Looking for photos that are new since last time. Usually over in a moment.
        case checking
        /// Analyzing photos that have not been seen before.
        case scanning(done: Int, total: Int)
        /// Grouping and naming.
        case nesting
    }

    @Published private(set) var authorization: PHAuthorizationStatus
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var snapshot: NestSnapshot
    /// Photos in the library, as of the last look.
    @Published private(set) var libraryCount = 0
    /// Photos analyzed so far (kept across launches).
    @Published private(set) var scannedCount = 0
    /// Seconds left in the current scan, once there is enough data to estimate.
    @Published private(set) var secondsRemaining: Double?
    /// The last look at the library found no photos at all (usually limited access with nothing selected).
    @Published private(set) var sawEmptyLibrary = false
    /// Which photos are nested: all of them, or a date range.
    @Published private(set) var scope: PhotoScope
    @Published var errorMessage: String?

    private let worker: NestWorker
    private let snapshotStore: NestSnapshotStore
    private let scopeStore: PhotoScopeStore
    private var task: Task<Void, Never>?
    private var stop = StopSignal()
    private var skipNestingOnStop = false
    private var interruptedByBackground = false
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var scanStart: (date: Date, done: Int)?

    init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nests", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        worker = NestWorker(directory: directory)
        snapshotStore = NestSnapshotStore(directory: directory)
        snapshot = snapshotStore.load()
        scopeStore = PhotoScopeStore(directory: directory)
        scope = scopeStore.load()
        scannedCount = worker.store.count
        authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    // MARK: - Derived state

    var hasAccess: Bool { authorization == .authorized || authorization == .limited }
    var isBusy: Bool { phase != .idle }
    /// Nests can be edited at any time except the few seconds they are being regrouped.
    var canEdit: Bool { phase != .nesting }

    /// Nests to show, largest first.
    var visibleNests: [Nest] {
        snapshot.nests.filter { !$0.isHidden }.sorted {
            $0.photoCount != $1.photoCount ? $0.photoCount > $1.photoCount : $0.title < $1.title
        }
    }

    var hiddenNests: [Nest] { snapshot.nests.filter(\.isHidden) }

    var nestedPhotoCount: Int { visibleNests.reduce(0) { $0 + $1.photoCount } }

    func nest(withID id: Nest.ID) -> Nest? { snapshot.nests.first { $0.id == id } }

    /// A scan was started earlier and has photos left to look at.
    var hasUnfinishedScan: Bool {
        !isBusy && scannedCount > 0 && libraryCount > 0 && scannedCount < libraryCount && snapshot.nests.isEmpty
    }

    // MARK: - Access

    func requestAccess() async {
        authorization = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        // Don't start scanning yet: the next screen lets the user pick all photos or a date range.
        if hasAccess { libraryCount = photoCount(in: scope) }
    }

    func refreshAuthorization() {
        authorization = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    // MARK: - Running

    /// Scans any new photos, then builds nests (first time) or grows the existing ones.
    func start(rebuild: Bool = false) {
        guard hasAccess, task == nil else { return }
        errorMessage = nil
        stop = StopSignal()
        skipNestingOnStop = false
        interruptedByBackground = false
        scanStart = nil
        secondsRemaining = nil
        phase = .checking
        UIApplication.shared.isIdleTimerDisabled = true
        beginBackgroundGrace()

        let worker = worker
        let stop = stop
        let scope = scope
        // The engine lives as long as the app, so the task may hold it strongly.
        let engine = self
        task = Task.detached(priority: .userInitiated) {
            let failure: String?
            do {
                let listing = worker.listLibrary(scope: scope)
                try worker.scan(listing, stop: stop) { done, total in
                    Task { @MainActor in engine.reportProgress(done: done, total: total) }
                }

                // Read the snapshot as late as possible so edits made while scanning survive.
                let proceed = await engine.shouldNestAfterScan()
                let current = await engine.snapshot
                if proceed, rebuild || worker.needsNesting(current, listing: listing) {
                    let latest = await MainActor.run { () -> NestSnapshot in
                        engine.phase = .nesting
                        return engine.snapshot
                    }
                    let next = worker.nest(latest, listing: listing, rebuild: rebuild, stop: stop)
                    await engine.adopt(next)
                }
                let pending = worker.pendingCount(in: listing)
                await MainActor.run {
                    engine.libraryCount = listing.ids.count
                    engine.sawEmptyLibrary = listing.ids.isEmpty
                    engine.scannedCount = listing.ids.count - pending
                }
                failure = nil
            } catch {
                failure = error.localizedDescription
            }
            await engine.finish(failure: failure)
        }
    }

    func photoCount(in scope: PhotoScope) -> Int {
        hasAccess ? NestWorker.photoCount(in: scope) : 0
    }

    /// Changes which photos are nested. Existing nests are regrouped for the new set.
    func setScope(_ new: PhotoScope) {
        guard new != scope, !isBusy else { return }
        scope = new
        scopeStore.save(new)
        sawEmptyLibrary = false
        libraryCount = photoCount(in: new)
        if !snapshot.nests.isEmpty { start(rebuild: true) }
    }

    /// Stops scanning and keeps what has been analyzed, without nesting.
    func pause() {
        skipNestingOnStop = true
        stop.request()
    }

    /// Stops scanning and builds nests from the photos analyzed so far.
    /// The rest are picked up the next time a scan runs.
    func nestWhatIsScanned() {
        skipNestingOnStop = false
        stop.request()
    }

    /// Throws away the current grouping and nests everything again.
    /// Names the user typed and albums already saved carry over where nests still match.
    func rebuild() {
        start(rebuild: true)
    }

    private func shouldNestAfterScan() -> Bool {
        !(stop.isRequested && skipNestingOnStop)
    }

    private func reportProgress(done: Int, total: Int) {
        guard task != nil, phase != .nesting else { return }
        libraryCount = total
        scannedCount = done
        guard done < total else { return }
        phase = .scanning(done: done, total: total)

        if let start = scanStart {
            let elapsed = Date().timeIntervalSince(start.date)
            let processed = done - start.done
            if elapsed > 3, processed > 30 {
                secondsRemaining = Double(total - done) / (Double(processed) / elapsed)
            }
        } else {
            scanStart = (Date(), done)
        }
    }

    private func adopt(_ next: NestSnapshot) {
        withAnimation(.snappy) { snapshot = next }
        persist()
    }

    private func finish(failure: String?) {
        task = nil
        phase = .idle
        secondsRemaining = nil
        UIApplication.shared.isIdleTimerDisabled = false
        endBackgroundGrace()
        if let failure { errorMessage = failure }
    }

    // MARK: - App lifecycle

    /// Call when the app returns to the foreground.
    func appBecameActive() {
        refreshAuthorization()
        guard hasAccess, task == nil else { return }
        // "-autostart" lets UI tests and screenshot runs skip the first tap.
        let autostart = ProcessInfo.processInfo.arguments.contains("-autostart")
        if interruptedByBackground || !snapshot.nests.isEmpty || autostart {
            // Resume an interrupted scan, or quietly pick up photos taken since last time.
            start()
        } else {
            libraryCount = NestWorker.photoCount(in: scope)
            // Photos may have been selected, or full access granted, while the app was away.
            if libraryCount > 0 { sawEmptyLibrary = false }
        }
    }

    private func beginBackgroundGrace() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Nesting") { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                // Out of background time: stop cleanly. Progress is already saved.
                if self.task != nil {
                    self.interruptedByBackground = true
                    self.pause()
                }
                self.endBackgroundGrace()
            }
        }
    }

    private func endBackgroundGrace() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - Editing nests

    func rename(_ id: Nest.ID, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update(id) {
            $0.title = trimmed
            $0.hasCustomTitle = true
        }
    }

    func setHidden(_ hidden: Bool, for id: Nest.ID) {
        update(id) { $0.isHidden = hidden }
    }

    func setCover(_ assetID: String, for id: Nest.ID) {
        update(id) { $0.coverAssetID = assetID }
    }

    /// Moves every photo of `source` into `target` and removes `source`.
    func merge(_ source: Nest.ID, into target: Nest.ID) {
        guard source != target, let from = nest(withID: source), let into = nest(withID: target) else { return }
        let combined = PhotoLibrary.sortedNewestFirst(into.assetIDs + from.assetIDs.filter { !into.assetIDs.contains($0) })
        snapshot.nests.removeAll { $0.id == source }
        update(target) {
            $0.assetIDs = combined
            $0.startDate = [into.startDate, from.startDate].compactMap { $0 }.min()
            $0.endDate = [into.endDate, from.endDate].compactMap { $0 }.max()
        }
    }

    /// Takes photos out of a nest. They are remembered so they are not put back automatically.
    func remove(_ assetIDs: [String], from id: Nest.ID) {
        let removing = Set(assetIDs)
        snapshot.dismissedAssetIDs.append(contentsOf: assetIDs)
        update(id) {
            $0.assetIDs.removeAll { removing.contains($0) }
            if let cover = $0.coverAssetID, removing.contains(cover) { $0.coverAssetID = $0.assetIDs.first }
        }
        snapshot.nests.removeAll { $0.assetIDs.isEmpty }
        persist()
    }

    private func update(_ id: Nest.ID, _ change: (inout Nest) -> Void) {
        guard let index = snapshot.nests.firstIndex(where: { $0.id == id }) else { return }
        change(&snapshot.nests[index])
        persist()
    }

    private func persist() {
        do {
            try snapshotStore.save(snapshot)
        } catch {
            errorMessage = "Couldn't save your nests: \(error.localizedDescription)"
        }
    }

    // MARK: - Saving to Photos

    /// Creates an album in Photos for the nest, or tops up the one made earlier.
    /// Photos are only ever added to albums, never removed or deleted.
    func saveToPhotos(_ id: Nest.ID) async throws {
        guard let nest = nest(withID: id) else { return }
        let library = PHPhotoLibrary.shared()

        var album: PHAssetCollection?
        if let identifier = nest.albumIdentifier {
            album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [identifier], options: nil).firstObject
        }
        if album == nil {
            var placeholderID: String?
            try await library.performChanges {
                let request = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: nest.title)
                placeholderID = request.placeholderForCreatedAssetCollection.localIdentifier
            }
            if let placeholderID {
                album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [placeholderID], options: nil).firstObject
            }
        }
        guard let album else { throw CocoaError(.fileWriteUnknown) }

        var alreadyThere = Set<String>()
        PHAsset.fetchAssets(in: album, options: nil).enumerateObjects { asset, _, _ in
            alreadyThere.insert(asset.localIdentifier)
        }
        let missing = nest.assetIDs.filter { !alreadyThere.contains($0) }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: missing, options: nil)
        let retitle = album.localizedTitle != nest.title

        if assets.count > 0 || retitle {
            try await library.performChanges {
                guard let request = PHAssetCollectionChangeRequest(for: album) else { return }
                if retitle { request.title = nest.title }
                if assets.count > 0 { request.addAssets(assets) }
            }
        }
        update(id) { $0.albumIdentifier = album.localIdentifier }
    }

    /// Whether the nest's album exists and already holds every photo under the current name.
    func isSavedAndCurrent(_ nest: Nest) -> Bool {
        guard let identifier = nest.albumIdentifier,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [identifier], options: nil).firstObject
        else { return false }
        return album.localizedTitle == nest.title
            && PHAsset.fetchAssets(in: album, options: nil).count >= nest.photoCount
    }
}
