import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum GIFExporter {
    static func export(source: URL, destination: URL, range: RecordingTrimRange, scale: Double,
                       fps: Int, progress: @escaping @MainActor (Float) -> Void) async throws {
        guard destination.pathExtension.lowercased() == "gif", !RecordingFileTransaction.sameFile(source, destination),
              scale > 0, scale <= 1, (1...24).contains(fps), range.duration <= 600 / Double(fps) else {
            throw RecordingFailure.message("GIF 最多支持 600 帧。请缩短选区或降低帧率。")
        }
        let count = max(1, Int(ceil(range.duration * Double(fps))))
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw RecordingFailure.message("视频没有可读取的画面。") }
        let size = try await track.load(.naturalSize)
        let limit = min(1920, max(size.width, size.height) * scale)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: limit, height: limit)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".snap-\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: staging) }
        guard let writer = CGImageDestinationCreateWithURL(staging as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw RecordingFailure.message("无法创建 GIF 文件。")
        }
        CGImageDestinationSetProperties(writer, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let delay = range.duration / Double(count)
        let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary
        for index in 0..<count {
            try Task.checkCancellation()
            let t = CMTime(seconds: range.start + Double(index) * delay, preferredTimescale: 60000)
            let frame = try await generator.image(at: t)
            CGImageDestinationAddImage(writer, frame.image, properties)
            await progress(Float(index + 1) / Float(count))
        }
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(writer), let check = CGImageSourceCreateWithURL(staging as CFURL, nil),
              CGImageSourceGetCount(check) == count, CGImageSourceCreateImageAtIndex(check, count - 1, nil) != nil else {
            throw RecordingFailure.message("GIF 生成失败，未替换原文件。")
        }
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
        } else { try FileManager.default.moveItem(at: staging, to: destination) }
    }
}
