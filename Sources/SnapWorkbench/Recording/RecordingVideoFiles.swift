import AVFoundation
import Foundation

/// A sibling staging file ensures failures/cancellation never publish a partial movie.
struct RecordingFileTransaction {
    let destination: URL
    let staging: URL

    init(destination: URL) throws {
        guard destination.isFileURL, ["mov", "mp4"].contains(destination.pathExtension.lowercased()) else {
            throw RecordingFailure.message("请选择本地 .mov 或 .mp4 文件。")
        }
        self.destination = destination
        staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".snap-recording-\(UUID().uuidString).\(destination.pathExtension)")
    }

    func commit() throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: destination)
        }
        let size = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw RecordingFailure.message("目标视频为空，保存失败。") }
    }

    func discard() { try? FileManager.default.removeItem(at: staging) }

    static func sameFile(_ left: URL, _ right: URL) -> Bool {
        let lhs = left.standardizedFileURL.resolvingSymlinksInPath()
        let rhs = right.standardizedFileURL.resolvingSymlinksInPath()
        if lhs == rhs { return true }
        // Also reject a second hard-link name for the source video.
        let a = try? FileManager.default.attributesOfItem(atPath: lhs.path)
        let b = try? FileManager.default.attributesOfItem(atPath: rhs.path)
        return a?[.systemNumber] as? NSNumber == b?[.systemNumber] as? NSNumber
            && a?[.systemFileNumber] as? NSNumber != nil
            && a?[.systemFileNumber] as? NSNumber == b?[.systemFileNumber] as? NSNumber
    }
}

@MainActor
final class RecordingVideoExporter {
    private(set) var activeSession: AVAssetExportSession?
    var progress: Float { activeSession?.progress ?? 0 }
    func cancel() { activeSession?.cancelExport() }

    static func validate(_ url: URL) async throws -> Double {
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
            throw RecordingFailure.message("生成的视频为空，未保存。")
        }
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let playable = try await asset.load(.isPlayable)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard playable, !videoTracks.isEmpty, duration.isFinite, duration > 0 else {
            throw RecordingFailure.message("生成的视频无法播放或没有有效画面，未保存。")
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 64, height: 64)
        // Verify decoding, not only the existence of a container/header.
        _ = try await generator.image(at: .zero)
        return duration
    }

    func export(asset: AVAsset, to url: URL, range: CMTimeRange? = nil, mixAudio: Bool = true) async throws {
        try Task.checkCancellation()
        guard activeSession == nil else { throw RecordingFailure.message("已有视频正在导出。") }
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw RecordingFailure.message("当前视频格式无法导出。")
        }
        let fileType: AVFileType = url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov
        guard session.supportedFileTypes.contains(fileType) else {
            throw RecordingFailure.message("当前视频不支持所选容器，请改用 MOV。")
        }
        if let range { session.timeRange = range }
        session.shouldOptimizeForNetworkUse = false
        if mixAudio {
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            if tracks.count > 1 {
                let mix = AVMutableAudioMix()
                mix.inputParameters = tracks.map {
                    let parameters = AVMutableAudioMixInputParameters(track: $0)
                    parameters.setVolume(1, at: .zero)
                    return parameters
                }
                session.audioMix = mix
            }
        }
        try Task.checkCancellation()
        activeSession = session
        defer { activeSession = nil }
        // Local SDK's swiftinterface declares this async overlay back-deployed to macOS 10.15.
        // It wraps exportAsynchronously and cancellation; no macOS 15-only recording API is used.
        try await session.export(to: url, as: fileType)
        guard session.status == .completed else {
            throw session.error ?? RecordingFailure.message("视频导出未完成。")
        }
        try Task.checkCancellation()
        _ = try await Self.validate(url)
    }

    func trim(source: URL, destination: URL, range: RecordingTrimRange) async throws {
        guard !RecordingFileTransaction.sameFile(source, destination) else {
            throw RecordingFailure.message("请另选输出文件，不能覆盖正在裁剪的原视频。")
        }
        let transaction = try RecordingFileTransaction(destination: destination)
        defer { transaction.discard() }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        _ = try RecordingTrimRange(start: range.start, end: range.end, assetDuration: duration)
        try await export(asset: asset, to: transaction.staging, range: range.cmTimeRange)
        try Task.checkCancellation()
        try transaction.commit()
    }
}
