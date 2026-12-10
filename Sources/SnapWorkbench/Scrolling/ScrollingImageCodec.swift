import AppKit
import ImageIO

/// Pixel conversion and file decoding; deliberately independent of ScreenCaptureService.
enum ScrollingImageCodec {
    static func pixels(from image: CGImage, limits: ScrollingLimits = ScrollingLimits()) throws -> ScrollingPixels {
        let width = image.width, height = image.height
        guard width > 0, height > 0, width <= limits.maximumInputPixels / height else {
            throw ScrollingStitchError.invalidImage
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let success = bytes.withUnsafeMutableBytes { storage -> Bool in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard success else { throw ScrollingStitchError.invalidImage }
        return try ScrollingPixels(width: width, height: height, rgba: bytes)
    }

    static func load(url: URL, limits: ScrollingLimits = ScrollingLimits()) throws -> ScrollingPixels {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= limits.maximumInputPixels / height else {
            throw ScrollingStitchError.invalidImage
        }
        // Apply EXIF orientation, and reject oversized files BEFORE allocating their decoded pixels.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ScrollingStitchError.invalidImage
        }
        return try pixels(from: image, limits: limits)
    }

    static func cgImage(from pixels: ScrollingPixels) throws -> CGImage {
        let data = Data(pixels.rgba) as CFData
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(width: pixels.width, height: pixels.height, bitsPerComponent: 8,
                                  bitsPerPixel: 32, bytesPerRow: pixels.width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ScrollingStitchError.invalidImage
        }
        return image
    }

    @MainActor static func image(from pixels: ScrollingPixels) throws -> NSImage {
        NSImage(cgImage: try cgImage(from: pixels), size: NSSize(width: pixels.width, height: pixels.height))
    }

    static func thumbnail(_ pixels: ScrollingPixels) -> ScrollingPixels {
        let scale = min(1, min(240.0 / Double(pixels.width), 150.0 / Double(pixels.height)))
        let width = max(1, Int(Double(pixels.width) * scale))
        let height = max(1, Int(Double(pixels.height) * scale))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let source = ((y * pixels.height / height) * pixels.width + x * pixels.width / width) * 4
                let target = (y * width + x) * 4
                for c in 0..<4 { bytes[target + c] = pixels.rgba[source + c] }
            }
        }
        // Dimensions and byte count are constructed together above.
        return try! ScrollingPixels(width: width, height: height, rgba: bytes)
    }
}

struct ScrollingSessionSnapshot: Sendable {
    let count: Int
    let width: Int
    let height: Int
    let bytes: Int
    let lastHeight: Int
    let pendingHeight: Int
    let lastPreview: ScrollingPixels?
    let pendingPreview: ScrollingPixels?
    let alignment: ScrollingAlignment?
}

/// Serializes matching/decoding away from the main actor. A cancelled operation cannot commit a frame.
actor ScrollingCaptureEngine {
    private var stitcher = ScrollingStitcher()
    private var pending: ScrollingPixels?

    func snapshot() -> ScrollingSessionSnapshot {
        ScrollingSessionSnapshot(count: stitcher.frameCount, width: stitcher.width, height: stitcher.outputHeight,
                                 bytes: stitcher.storedBytes, lastHeight: stitcher.lastFrame?.height ?? 0,
                                 pendingHeight: pending?.height ?? 0,
                                 lastPreview: stitcher.lastFrame.map(ScrollingImageCodec.thumbnail),
                                 pendingPreview: pending.map(ScrollingImageCodec.thumbnail),
                                 alignment: stitcher.alignments.last)
    }

    func append(cgImage: CGImage) throws -> ScrollingStitcher.AppendResult {
        try Task.checkCancellation()
        return try append(ScrollingImageCodec.pixels(from: cgImage))
    }

    func append(url: URL) throws -> ScrollingStitcher.AppendResult {
        try Task.checkCancellation()
        return try append(ScrollingImageCodec.load(url: url))
    }

    private func append(_ pixels: ScrollingPixels) throws -> ScrollingStitcher.AppendResult {
        try Task.checkCancellation()
        guard pending == nil else { throw ScrollingStitchError.invalidOverlap }
        var candidate = stitcher
        let result = try candidate.append(pixels)
        try Task.checkCancellation()
        if case .needsManual = result { pending = pixels }
        stitcher = candidate
        return result
    }

    func applyManual(overlap: Int, header: Int, footer: Int) throws {
        try Task.checkCancellation()
        guard let pixels = pending else { throw ScrollingStitchError.empty }
        var candidate = stitcher
        _ = try candidate.append(pixels, manual: ScrollingAlignment(overlap: overlap, header: header, footer: footer, confidence: 0))
        try Task.checkCancellation()
        stitcher = candidate
        pending = nil
    }

    func discardPending() { pending = nil }
    func undo() { pending = nil; stitcher.undo() }
    func reset() { pending = nil; stitcher = ScrollingStitcher() }
    func render() throws -> ScrollingPixels { try Task.checkCancellation(); return try stitcher.render() }
}
