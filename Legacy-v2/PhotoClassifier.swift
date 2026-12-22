import Foundation
import SwiftUI
import Photos
import Vision
import CoreML
import BackgroundTasks

class PhotoClassifier: ObservableObject {
    @Published var isProcessing = false
    @Published var clusterStatus: String = ""
    @Published var progress: Double = 0.0
    @Published var processedCount: Int = 0
    @Published var totalToProcess: Int = 0
    @Published var isSavingAlbums = false
    @Published var estimatedSaveTimeText: String = ""
    @Published var createdAlbums: [(id: String, title: String, assets: [PHAsset])] = []
    @Published var selectedStartDate: Date?
    @Published var selectedEndDate: Date?

    @AppStorage("clusterCount") private var clusterCount: Double = 10.0
    private let albumNameKey = "CustomAlbumNames"
    private let batchKey = "CurrentPhotoBatchIndex"
    private let startDateKey = "ClassificationStartDate"
    private let endDateKey = "ClassificationEndDate"
    private let batchSize = 100
    private var isCancelled = false
    private var model: clip_vision?

    private var customNames: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: albumNameKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: albumNameKey) }
    }

    var currentClusterCount: Int { Int(clusterCount) }

    init() {
        if let storedStartInterval = UserDefaults.standard.object(forKey: startDateKey) as? Double {
            selectedStartDate = Date(timeIntervalSince1970: storedStartInterval)
        }
        if let storedEndInterval = UserDefaults.standard.object(forKey: endDateKey) as? Double {
            selectedEndDate = Date(timeIntervalSince1970: storedEndInterval)
        }

        selectedStartDate = sanitizedStartDate(selectedStartDate)
        selectedEndDate = sanitizedEndDate(selectedEndDate)

        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        self.model = try? clip_vision(configuration: config)
        if model == nil {
            print("❌ Failed to load CLIP model")
        }
    }

    func classifyPhotos(clusterCount: Int, startDate: Date?, endDate: Date?, completion: @escaping () -> Void) {
        isProcessing = true
        clusterStatus = "Requesting photo library access..."

        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async {
                    self.clusterStatus = "Photo access denied."
                    self.isProcessing = false
                }
                return
            }

            DispatchQueue.global(qos: .userInitiated).async {
                self.processPhotos(clusterCount: clusterCount, startDate: startDate, endDate: endDate, completion: completion)
            }
        }
    }

    func resumeOrStartClassification(startDate: Date? = nil, endDate: Date? = nil) {
        print("🟢 Starting/resuming classification")
        isCancelled = false

        let incomingStart = sanitizedStartDate(startDate)
        let incomingEnd = sanitizedEndDate(endDate)

        let previousStart = selectedStartDate
        let previousEnd = selectedEndDate

        let appliedStart = incomingStart ?? previousStart
        var appliedEnd = incomingEnd ?? previousEnd

        if let start = appliedStart, let end = appliedEnd, end < start {
            appliedEnd = sanitizedEndDate(start)
        }

        let filterChanged = !datesEqual(appliedStart, previousStart) || !datesEqual(appliedEnd, previousEnd)
        if filterChanged {
            UserDefaults.standard.removeObject(forKey: batchKey)
        }

        selectedStartDate = appliedStart
        selectedEndDate = appliedEnd
        persistDate(selectedStartDate, key: startDateKey)
        persistDate(selectedEndDate, key: endDateKey)

        classifyPhotos(clusterCount: currentClusterCount, startDate: selectedStartDate, endDate: selectedEndDate) {
            NotificationCenter.default.post(name: .promptToOpenPhotos, object: nil)
        }
    }

    func cancelProcessing() {
        isCancelled = true
        DispatchQueue.main.async {
            self.clusterStatus = "Processing cancelled."
            self.isProcessing = false
            self.isSavingAlbums = false
        }
    }

    private func processPhotos(clusterCount: Int, startDate: Date?, endDate: Date?, completion: @escaping () -> Void) {
        let fetchOptions = PHFetchOptions()

        var predicates: [NSPredicate] = []
        if let startDate {
            predicates.append(NSPredicate(format: "creationDate >= %@", startDate as NSDate))
        }
        if let endDate {
            predicates.append(NSPredicate(format: "creationDate <= %@", endDate as NSDate))
        }
        if !predicates.isEmpty {
            fetchOptions.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }
        fetchOptions.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]

        let allAssets = PHAsset.fetchAssets(with: .image, options: fetchOptions)
        let total = allAssets.count
        let savedIndex = UserDefaults.standard.integer(forKey: batchKey)
        let startIndex = min(savedIndex, max(total - 1, 0))

        print("📸 Starting photo batch from index \(startIndex) to \(total)")

        DispatchQueue.main.async {
            self.totalToProcess = total
            self.processedCount = 0
            self.clusterStatus = "Fetching photos..."
        }

        let imageManager = PHCachingImageManager()
        let options = PHImageRequestOptions()
        options.isSynchronous = false
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true

        var embeddings: [[Float]] = []
        var assetMap: [PHAsset] = []

        for batchStart in stride(from: startIndex, to: total, by: batchSize) {
            if isCancelled { break }

            autoreleasepool {
                let batchEnd = min(batchStart + batchSize, total)

                for i in batchStart..<batchEnd {
                    if self.isCancelled { break }

                    let asset = allAssets.object(at: i)
                    let semaphore = DispatchSemaphore(value: 0)
                    var fetchedImage: UIImage?

                    print("🖼 Requesting image \(i)")

                    imageManager.requestImage(for: asset,
                                              targetSize: CGSize(width: 224, height: 224),
                                              contentMode: .aspectFit,
                                              options: options) { image, info in
                        if let image = image {
                            fetchedImage = image
                            semaphore.signal()
                            return
                        }

                        if let inCloud = info?[PHImageResultIsInCloudKey] as? Bool, inCloud {
                            let dataOptions = PHImageRequestOptions()
                            dataOptions.deliveryMode = .highQualityFormat
                            dataOptions.isNetworkAccessAllowed = true
                            imageManager.requestImageDataAndOrientation(for: asset, options: dataOptions) { data, _, _, _ in
                                if let data, let fullImage = UIImage(data: data) {
                                    fetchedImage = fullImage
                                }
                                semaphore.signal()
                            }
                        } else {
                            semaphore.signal()
                        }
                    }

                    _ = semaphore.wait(timeout: .now() + 30)

                    guard let image = fetchedImage else {
                        print("⚠️ Failed to load image \(i) — skipping")
                        continue
                    }

                    guard let cgImage = image.cgImage else {
                        print("⚠️ Failed to convert image \(i) to CGImage")
                        continue
                    }

                    guard let buffer = pixelBuffer(from: cgImage) else {
                        print("⚠️ Failed to create pixel buffer for image \(i)")
                        continue
                    }

                    guard let result = try? self.model?.prediction(input: buffer) else {
                        print("⚠️ Model prediction failed for image \(i)")
                        continue
                    }

                    let emb = result.var_1049
                    let floatArray = (0..<emb.count).map { Float(truncating: emb[$0]) }
                    embeddings.append(floatArray)
                    assetMap.append(asset)

                    DispatchQueue.main.async {
                        self.processedCount += 1
                        self.progress = Double(self.processedCount) / Double(total)
                        print("🔄 Processed \(self.processedCount)/\(total)")
                    }
                }

                UserDefaults.standard.set(batchEnd, forKey: self.batchKey)
                DispatchQueue.main.async {
                    self.clusterStatus = "Processed \(batchEnd) of \(total) photos..."
                }
            }
        }

        DispatchQueue.main.async {
            guard !self.isCancelled else { return }
            guard !assetMap.isEmpty else {
                self.clusterStatus = "No photos available for nesting."
                self.isProcessing = false
                completion()
                return
            }

            let effectiveClusterCount = max(1, min(clusterCount, embeddings.count))
            self.clusterStatus = "Nesting \(embeddings.count) photos into \(effectiveClusterCount) nests..."
            let labels = self.kMeansCluster(embeddings: embeddings, k: effectiveClusterCount)
            self.savePhotosToAlbums(assets: assetMap, labels: labels, completion: completion)
        }
    }

    private func kMeansCluster(embeddings: [[Float]], k: Int) -> [Int] {
        var centroids = Array(embeddings.prefix(k))
        var assignments = [Int](repeating: 0, count: embeddings.count)

        for _ in 0..<10 {
            for (i, emb) in embeddings.enumerated() {
                let distances = centroids.map { euclideanDistance($0, emb) }
                assignments[i] = distances.enumerated().min(by: { $0.1 < $1.1 })!.0
            }

            for j in 0..<k {
                let clusterPoints = zip(embeddings, assignments).filter { $0.1 == j }.map { $0.0 }
                if !clusterPoints.isEmpty {
                    var newCentroid = [Float](repeating: 0, count: clusterPoints[0].count)
                    for point in clusterPoints {
                        for i in 0..<point.count {
                            newCentroid[i] += point[i]
                        }
                    }
                    for i in 0..<newCentroid.count {
                        newCentroid[i] /= Float(clusterPoints.count)
                    }
                    centroids[j] = newCentroid
                }
            }
        }

        return assignments
    }

    private func euclideanDistance(_ a: [Float], _ b: [Float]) -> Float {
        return sqrt(zip(a, b).map { ($0 - $1) * ($0 - $1) }.reduce(0, +))
    }

    private func savePhotosToAlbums(assets: [PHAsset], labels: [Int], completion: @escaping () -> Void) {
        DispatchQueue.main.async {
            self.isSavingAlbums = true
            self.clusterStatus = "Saving to albums..."
            let estimatedSeconds = Double(assets.count) / 55.0
            let minutes = Int(estimatedSeconds) / 60
            let seconds = Int(estimatedSeconds) % 60
            self.estimatedSaveTimeText = "Saving \(assets.count) photos to albums (~\(minutes)m \(seconds)s)..."
        }

        let grouped = Dictionary(grouping: zip(assets, labels), by: { $0.1 })
        let sortedLabels = grouped.keys.sorted()
        var createdAlbumsMap: [Int: String] = [:]

        PHPhotoLibrary.shared().performChanges {
            for label in sortedLabels {
                let title = "Nest \(label + 1)"
                let creationRequest = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
                let placeholder = creationRequest.placeholderForCreatedAssetCollection
                createdAlbumsMap[label] = placeholder.localIdentifier
            }
        } completionHandler: { success, error in
            if success {
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 1.0) {
                    for label in sortedLabels {
                        guard let albumID = createdAlbumsMap[label] else { continue }
                        let fetchResult = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [albumID], options: nil)
                        guard let album = fetchResult.firstObject else { continue }
                        let assetsToAdd = grouped[label]?.map { $0.0 } ?? []

                        PHPhotoLibrary.shared().performChanges {
                            let request = PHAssetCollectionChangeRequest(for: album)
                            request?.addAssets(assetsToAdd as NSArray)
                        }
                    }

                    DispatchQueue.main.async {
                        self.isProcessing = false
                        self.isSavingAlbums = false
                        self.clusterStatus = "Nesting complete. Albums created."
                        UserDefaults.standard.removeObject(forKey: self.batchKey)
                        NotificationCenter.default.post(name: .promptToOpenPhotos, object: nil)
                        completion()

                        self.createdAlbums = sortedLabels.compactMap { label in
                            guard let albumID = createdAlbumsMap[label] else { return nil }
                            let assetPairs = grouped[label] ?? []
                            let assets = assetPairs.map { $0.0 }
                            let title = self.customNames[albumID] ?? "Nest \(label + 1)"
                            return (id: albumID, title: title, assets: assets)
                        }

                        self.applyCustomNamesToCreatedAlbums()
                    }
                }
            } else {
                DispatchQueue.main.async {
                    self.isProcessing = false
                    self.isSavingAlbums = false
                    self.clusterStatus = "Error: \(error?.localizedDescription ?? "Unknown")"
                    completion()
                }
            }
        }
    }

    private func applyCustomNamesToCreatedAlbums() {
        createdAlbums = createdAlbums.map { album in
            let customName = customNames[album.id] ?? album.title
            return (id: album.id, title: customName, assets: album.assets)
        }
    }

    func renameAlbums() {
        var updatedNames = customNames
        for album in createdAlbums {
            updatedNames[album.id] = album.title
        }
        customNames = updatedNames
        applyCustomNamesToCreatedAlbums()
        updatedNames.forEach { print("\($0.key): \($0.value)") }
    }

    private func sanitizedStartDate(_ date: Date?) -> Date? {
        guard let date else { return nil }
        return Calendar.current.startOfDay(for: date)
    }

    private func sanitizedEndDate(_ date: Date?) -> Date? {
        guard let date else { return nil }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        var components = DateComponents()
        components.day = 1
        components.second = -1
        return calendar.date(byAdding: components, to: start) ?? start
    }

    private func persistDate(_ date: Date?, key: String) {
        if let date {
            UserDefaults.standard.set(date.timeIntervalSince1970, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    private func datesEqual(_ lhs: Date?, _ rhs: Date?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (left?, right?):
            return abs(left.timeIntervalSince1970 - right.timeIntervalSince1970) < 0.5
        default:
            return false
        }
    }
}

import CoreVideo

func pixelBuffer(from cgImage: CGImage) -> CVPixelBuffer? {
    let width = 224
    let height = 224
    let attrs = [
        kCVPixelBufferCGImageCompatibilityKey: kCFBooleanTrue!,
        kCVPixelBufferCGBitmapContextCompatibilityKey: kCFBooleanTrue!
    ] as CFDictionary

    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                     kCVPixelFormatType_32ARGB, attrs,
                                     &pixelBuffer)

    guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
        return nil
    }

    CVPixelBufferLockBaseAddress(buffer, [])
    let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                            width: width,
                            height: height,
                            bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
    if let context = context {
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(buffer, [])
        return buffer
    }

    return nil
}
