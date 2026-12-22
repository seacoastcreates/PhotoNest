import SwiftUI
import Photos

/// A photo from the library, cropped to fill whatever frame it is given.
struct ThumbnailView: View {
    let assetID: String?
    /// Longest side the image will be shown at, in points.
    var side: CGFloat = 130

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?
    @State private var request: PHImageRequestID?

    var body: some View {
        Color.clear
            .background(AppTheme.surfaceBackground)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .task(id: assetID) { load() }
            .onDisappear {
                if let request { PhotoLibrary.cancel(request) }
                request = nil
            }
    }

    private func load() {
        image = nil
        guard let assetID else { return }
        let pixels = side * displayScale
        request = PhotoLibrary.requestImage(for: assetID, pixelSize: CGSize(width: pixels, height: pixels)) { result in
            image = result
        }
    }
}
