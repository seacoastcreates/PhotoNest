import Foundation
import CoreML
import CoreGraphics
import CoreVideo
import Accelerate

/// Turns images into CLIP embeddings with the bundled Core ML model.
final class ImageEmbedder {
    static let inputSide = 224
    static let dimension = 512

    private var model: clip_vision
    private var usingFallback: Bool

    init() throws {
        #if targetEnvironment(simulator)
        // The simulator has no Neural Engine and its GPU path cannot run this model.
        usingFallback = true
        #else
        usingFallback = false
        #endif
        model = try Self.loadModel(cpuOnly: usingFallback)
    }

    private static func loadModel(cpuOnly: Bool) throws -> clip_vision {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = cpuOnly ? .cpuOnly : .all   // .all uses the Neural Engine when it can
        return try clip_vision(configuration: configuration)
    }

    /// Embeds a batch of images. The result has one entry per input, `nil` where an
    /// image could not be prepared.
    func embed(_ images: [CGImage]) throws -> [[Float]?] {
        var inputs = [clip_visionInput]()
        var slots = [Int]()
        for (index, image) in images.enumerated() {
            guard let buffer = Self.pixelBuffer(from: image) else { continue }
            inputs.append(clip_visionInput(image: buffer))
            slots.append(index)
        }
        var result = [[Float]?](repeating: nil, count: images.count)
        guard !inputs.isEmpty else { return result }

        var vectors = try model.predictions(inputs: inputs).map { Self.unitVector(from: $0.embedding) }
        if !usingFallback && vectors.allSatisfy({ $0 == nil }) {
            // The accelerated path produced nothing usable on this device. Use the CPU from here on.
            usingFallback = true
            model = try Self.loadModel(cpuOnly: true)
            vectors = try model.predictions(inputs: inputs).map { Self.unitVector(from: $0.embedding) }
        }
        for (slot, vector) in zip(slots, vectors) {
            result[slot] = vector
        }
        return result
    }

    private static func unitVector(from array: MLMultiArray) -> [Float]? {
        guard array.count == dimension else { return nil }
        var vector = (0..<dimension).map { array[$0].floatValue }
        var squared: Float = 0
        vDSP_svesq(vector, 1, &squared, vDSP_Length(dimension))
        let norm = squared.squareRoot()
        guard norm > 0, norm.isFinite else { return nil }
        var scale = 1 / norm
        vDSP_vsmul(vector, 1, &scale, &vector, 1, vDSP_Length(dimension))
        return vector
    }

    /// CLIP preprocessing: scale the short side to 224, then crop the centre square.
    /// (The colour normalisation lives inside the model.)
    static func pixelBuffer(from image: CGImage) -> CVPixelBuffer? {
        guard image.width > 0, image.height > 0 else { return nil }
        let side = inputSide
        let attributes = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary
        ] as CFDictionary

        var created: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, side, side, kCVPixelFormatType_32BGRA,
                                  attributes, &created) == kCVReturnSuccess,
              let buffer = created else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }

        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: side, height: side, bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        let scale = CGFloat(side) / CGFloat(min(image.width, image.height))
        let width = CGFloat(image.width) * scale
        let height = CGFloat(image.height) * scale
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (CGFloat(side) - width) / 2,
                                       y: (CGFloat(side) - height) / 2,
                                       width: width, height: height))
        return buffer
    }
}
