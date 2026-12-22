import Photos
import UIKit

/// Small conveniences for reading the photo library from the interface.
enum PhotoLibrary {
    private static let imageManager = PHCachingImageManager()
    private static let assetCache: NSCache<NSString, PHAsset> = {
        let cache = NSCache<NSString, PHAsset>()
        cache.countLimit = 4000
        return cache
    }()

    static func asset(for id: String) -> PHAsset? {
        if let cached = assetCache.object(forKey: id as NSString) { return cached }
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else { return nil }
        assetCache.setObject(asset, forKey: id as NSString)
        return asset
    }

    /// Requests an image sized for display. The handler may run twice: first with a
    /// quick low-quality version, then with the sharp one.
    @discardableResult
    static func requestImage(for id: String, pixelSize: CGSize, contentMode: PHImageContentMode = .aspectFill,
                             handler: @escaping (UIImage) -> Void) -> PHImageRequestID? {
        guard let asset = asset(for: id) else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        return imageManager.requestImage(for: asset, targetSize: pixelSize, contentMode: contentMode,
                                         options: options) { image, _ in
            if let image { handler(image) }
        }
    }

    static func cancel(_ request: PHImageRequestID) {
        imageManager.cancelImageRequest(request)
    }

    static func sortedNewestFirst(_ ids: [String]) -> [String] {
        var dates = [String: Date]()
        PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil).enumerateObjects { asset, _, _ in
            dates[asset.localIdentifier] = asset.creationDate
        }
        return ids.enumerated().sorted { a, b in
            let da = dates[a.element] ?? .distantPast, db = dates[b.element] ?? .distantPast
            return da != db ? da > db : a.offset < b.offset
        }.map(\.element)
    }
}
