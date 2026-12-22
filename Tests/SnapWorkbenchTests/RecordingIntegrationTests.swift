import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import SnapWorkbench

/// Exercises real encoders, containers, decoding and cancellation without screen/audio capture.
/// Serial execution keeps the AVFoundation work bounded while the application is under UI test.
@Suite(.serialized)
struct RecordingMediaIntegrationTests {
    @Test(.timeLimit(.minutes(1)), arguments: ["mov", "mp4"])
    @MainActor
    func trimsSyntheticMovieAndDecodesExpectedSourceFrames(container: String) async throws {
        let fixture = try await RecordingSyntheticMovie.make()
        defer { fixture.remove() }
        let sourceDuration = try await RecordingVideoExporter.validate(fixture.video)
        #expect(abs(sourceDuration - 3) < 0.05)

        let output = fixture.directory.appendingPathComponent("trimmed.\(container)")
        let range = try RecordingTrimRange(start: 0.75, end: 2.25, assetDuration: sourceDuration)
        let exporter = RecordingVideoExporter()
        try await exporter.trim(source: fixture.video, destination: output, range: range)

        let duration = try await RecordingVideoExporter.validate(output)
        #expect(abs(duration - 1.5) < 0.06)
        #expect(exporter.activeSession == nil)
        let asset = AVURLAsset(url: output)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try #require(tracks.first)
        #expect(tracks.count == 1)
        let size = try await track.load(.naturalSize)
        #expect(size == CGSize(width: 320, height: 180))
        let trackRange = try await track.load(.timeRange)
        #expect(abs(trackRange.duration.seconds - 1.5) < 0.06)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        #expect(audio.isEmpty)

        // Source is red in [0,1), green in [1,2), blue in [2,3).
        // These checks detect an ignored trim start, a wrong time offset, and a truncated tail.
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for (ticks, expectedChannel) in [(0, 0), (18, 1), (33, 2)] {
            let time = CMTime(value: Int64(ticks), timescale: 24)
            let frame = try await generator.image(at: time)
            #expect(abs(frame.actualTime.seconds - time.seconds) < 0.05)
            let pixel = try RecordingSyntheticMovie.centerPixel(frame.image)
            for other in (0...2) where other != expectedChannel {
                #expect(pixel[expectedChannel] > pixel[other] + 100)
            }
        }
        #expect(try fixture.stagingFiles().isEmpty)
        try fixture.preserveForQA(fixture.video, name: "synthetic-3s.mov")
        try fixture.preserveForQA(output, name: "synthetic-trim-1.5s.\(container)")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    @MainActor
    func cancellingActiveExportDoesNotPublishOrReplaceDestination(preserveExisting: Bool) async throws {
        let fixture = try await RecordingSyntheticMovie.make()
        defer { fixture.remove() }
        let destination = fixture.directory.appendingPathComponent("cancelled.mov")
        let original = Data("existing destination must survive cancellation".utf8)
        if preserveExisting { try original.write(to: destination) }
        let exporter = RecordingVideoExporter()
        let range = try RecordingTrimRange(start: 0.25, end: 2.75, assetDuration: 3)
        var finished = false
        let operation = Task { @MainActor in
            defer { finished = true }
            try await exporter.trim(source: fixture.video, destination: destination, range: range)
        }
        do {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while exporter.activeSession == nil && !finished && ContinuousClock.now < deadline {
                // Yield while source properties load, then cancel an actual started export.
                // No fixed sleep or pre-cancelled-task shortcut determines the outcome.
                await Task.yield()
            }
            let active = try #require(exporter.activeSession, "Must cancel an actual active export")
            try #require(active.status != .completed)
            if preserveExisting { exporter.cancel() } else { operation.cancel() }
            switch await operation.result {
            case .success: Issue.record("A cancelled export unexpectedly reported success")
            case .failure(let error): #expect(error is CancellationError)
            }
        } catch {
            operation.cancel()
            _ = await operation.result
            throw error
        }
        #expect(exporter.activeSession == nil)
        if preserveExisting { #expect(try Data(contentsOf: destination) == original) }
        else { #expect(!FileManager.default.fileExists(atPath: destination.path)) }
        #expect(try fixture.stagingFiles().isEmpty)
        // Cancelling the export must not damage the source movie either.
        let sourceDuration = try await RecordingVideoExporter.validate(fixture.video)
        #expect(abs(sourceDuration - 3) < 0.05)
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func mixesTwoSyntheticAudioTracksAndDecodesBothTones() async throws {
        let fixture = try await RecordingSyntheticMovie.make()
        defer { fixture.remove() }
        let source = AVURLAsset(url: fixture.video)
        let videoTracks = try await source.loadTracks(withMediaType: .video)
        let video = try #require(videoTracks.first)
        let composition = AVMutableComposition()
        let compositionVideo = try #require(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: 3, preferredTimescale: 48_000))
        try compositionVideo.insertTimeRange(range, of: video, at: .zero)
        for frequency in [440.0, 880.0] {
            let audioURL = fixture.directory.appendingPathComponent("tone-\(Int(frequency)).caf")
            try RecordingSyntheticMovie.writeTone(to: audioURL, frequency: frequency)
            let asset = AVURLAsset(url: audioURL)
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            let sourceTrack = try #require(tracks.first)
            let track = try #require(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
            try track.insertTimeRange(range, of: sourceTrack, at: .zero)
        }
        let inputAudio = try await composition.loadTracks(withMediaType: .audio)
        #expect(inputAudio.count == 2)
        let output = fixture.directory.appendingPathComponent("mixed.mov")
        let exporter = RecordingVideoExporter()
        // This is the same export/mix path used when recording both system audio and microphone.
        try await exporter.export(asset: composition, to: output)
        let duration = try await RecordingVideoExporter.validate(output)
        #expect(abs(duration - 3) < 0.06)
        #expect(exporter.activeSession == nil)
        let mixedAsset = AVURLAsset(url: output)
        let mixedAudio = try await mixedAsset.loadTracks(withMediaType: .audio)
        #expect(mixedAudio.count == 1)
        let mixedTrack = try #require(mixedAudio.first)
        let samples = try RecordingSyntheticMovie.readMonoAudio(asset: mixedAsset, track: mixedTrack)
        #expect(samples.count > 100_000)
        // Track count alone could pass if one source was accidentally discarded. Decode AAC to
        // PCM and measure both frequencies, plus a frequency absent from either source.
        let lowTone = RecordingSyntheticMovie.amplitude(samples, frequency: 440)
        let highTone = RecordingSyntheticMovie.amplitude(samples, frequency: 880)
        let absentTone = RecordingSyntheticMovie.amplitude(samples, frequency: 5_000)
        #expect(lowTone > 0.08, "440 Hz source must survive the mix: \(lowTone)")
        #expect(highTone > 0.08, "880 Hz source must survive the mix: \(highTone)")
        #expect(absentTone < 0.02)
        try fixture.preserveForQA(output, name: "synthetic-mix-440-880.mov")
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func validationRejectsEmptyAndTruncatedMovie() async throws {
        let fixture = try await RecordingSyntheticMovie.make()
        defer { fixture.remove() }
        let empty = fixture.directory.appendingPathComponent("empty.mov")
        try Data().write(to: empty)
        await #expect(throws: (any Error).self) { try await RecordingVideoExporter.validate(empty) }
        let truncated = fixture.directory.appendingPathComponent("truncated.mov")
        let header = try Data(contentsOf: fixture.video).prefix(32)
        try Data(header).write(to: truncated)
        await #expect(throws: (any Error).self) { try await RecordingVideoExporter.validate(truncated) }
    }
}

@MainActor
private struct RecordingSyntheticMovie {
    let directory: URL
    var video: URL { directory.appendingPathComponent("source.mov") }
    private static let sampleRate = 48_000.0

    static func make() async throws -> Self {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("RecordingIntegration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fixture = Self(directory: directory)
        do { try await writeVideo(to: fixture.video) }
        catch { fixture.remove(); throw error }
        return fixture
    }

    /// Opt-in artifact retention for local UI QA; ordinary test runs still clean every fixture.
    /// Point RECORDING_QA_FIXTURE_DIRECTORY at the repository's ignored .build-cache/qa-fixtures.
    func preserveForQA(_ url: URL, name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["RECORDING_QA_FIXTURE_DIRECTORY"],
              !path.isEmpty else { return }
        let destination = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data(contentsOf: url).write(to: destination.appendingPathComponent(name), options: .atomic)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
    func stagingFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".snap-") }
    }

    private static func writeVideo(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 180,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 600_000, AVVideoMaxKeyFrameIntervalKey: 24]
        ])
        input.expectsMediaDataInRealTime = false
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attributes)
        try #require(writer.canAdd(input))
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RecordingFailure.message("Synthetic writer did not start") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        for frame in 0..<72 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw writer.error ?? RecordingFailure.message("Synthetic writer timed out")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            try Task.checkCancellation()
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(kCFAllocatorDefault, 320, 180, kCVPixelFormatType_32BGRA,
                                             attributes as CFDictionary, &buffer)
            try #require(status == kCVReturnSuccess)
            let pixels = try #require(buffer)
            try fill(pixels, frame: frame)
            guard adaptor.append(pixels, withPresentationTime: CMTime(value: Int64(frame), timescale: 24)) else {
                throw writer.error ?? RecordingFailure.message("Synthetic frame append failed")
            }
        }
        writer.endSession(atSourceTime: CMTime(value: 3, timescale: 1))
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? RecordingFailure.message("Synthetic movie was not completed") }
    }

    private static func fill(_ buffer: CVPixelBuffer, frame: Int) throws {
        let status = CVPixelBufferLockBaseAddress(buffer, [])
        try #require(status == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<180 {
            for x in 0..<320 {
                let offset = y * stride + x * 4
                base[offset] = frame / 24 == 2 ? 230 : 16
                base[offset + 1] = frame / 24 == 1 ? 230 : 16
                base[offset + 2] = frame / 24 == 0 ? 230 : 16
                base[offset + 3] = 255
                // A moving marker gives each frame actual changing content, away from center.
                if y < 30 && abs(x - frame * 4 % 320) < 4 {
                    base[offset] = 255; base[offset + 1] = 255; base[offset + 2] = 255
                }
            }
        }
    }

    static func centerPixel(_ image: CGImage) throws -> [Int] {
        let sample = try #require(image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)))
        var rgba = [UInt8](repeating: 0, count: 4)
        try rgba.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(sample, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return rgba.prefix(3).map(Int.init)
    }

    static func writeTone(to url: URL, frequency: Double) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let count = AVAudioFrameCount(sampleRate * 3)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count))
        buffer.frameLength = count
        let samples = try #require(buffer.floatChannelData)[0]
        for index in 0..<Int(count) {
            samples[index] = Float(0.15 * sin(2 * .pi * frequency * Double(index) / sampleRate))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    static func readMonoAudio(asset: AVAsset, track: AVAssetTrack) throws -> [Float] {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 1,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false
        ])
        try #require(reader.canAdd(output))
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? RecordingFailure.message("Mixed audio reader failed to start") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var result: [Float] = []
        while let sample = output.copyNextSampleBuffer() {
            let block = try #require(CMSampleBufferGetDataBuffer(sample))
            let length = CMBlockBufferGetDataLength(block)
            try #require(length.isMultiple(of: MemoryLayout<Float>.size))
            var values = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
            let status = values.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
            }
            try #require(status == noErr)
            result.append(contentsOf: values)
        }
        guard reader.status == .completed else { throw reader.error ?? RecordingFailure.message("Mixed audio decoding failed") }
        return result
    }

    static func amplitude(_ samples: [Float], frequency: Double) -> Double {
        // Analyze a full second away from AAC priming/trailing padding.
        let start = Int(sampleRate / 2)
        let count = min(Int(sampleRate), max(0, samples.count - start))
        guard count > 0 else { return 0 }
        var real = 0.0, imaginary = 0.0
        for index in 0..<count {
            let angle = 2 * .pi * frequency * Double(index) / sampleRate
            let value = Double(samples[start + index])
            real += value * cos(angle)
            imaginary += value * sin(angle)
        }
        return 2 * hypot(real, imaginary) / Double(count)
    }
}

import ImageIO

extension RecordingMediaIntegrationTests {
    @Test @MainActor func animatedGIFRespectsTrimScaleFrameCountAndCancellation() async throws {
        let fixture = try await RecordingSyntheticMovie.make()
        defer { fixture.remove() }
        let url = fixture.directory.appendingPathComponent("trim.gif")
        let range = try RecordingTrimRange(start: 1, end: 2, assetDuration: 3)
        try await GIFExporter.export(source: fixture.video, destination: url, range: range, scale: 0.5, fps: 5) { _ in }
        let image = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(image) == 5)
        let frame = try #require(CGImageSourceCreateImageAtIndex(image, 0, nil))
        #expect(frame.width == 160 && frame.height == 90)
        let color = try RecordingSyntheticMovie.centerPixel(frame)
        #expect(color[1] > color[0] + 100)
        let saved = try Data(contentsOf: url)
        let task = Task {
            try await GIFExporter.export(source: fixture.video, destination: url, range: range, scale: 1, fps: 10) { _ in }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: url) == saved)
    }

    @Test @MainActor func audioOnlyMemoEncodesRealPcmAndSkipsPausedSamples() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("recorded.m4a")
        let tone = folder.appendingPathComponent("tone.caf")
        try RecordingSyntheticMovie.writeTone(to: tone, frequency: 440)
        let asset = AVURLAsset(url: tone)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try #require(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: true])
        reader.add(output); try #require(reader.startReading())
        let session = SystemAudioMemo(url: url) { Issue.record("Failed to encode audio") }
        while let sample = output.copyNextSampleBuffer() {
            session.setPaused(true); session.consume(sample)
            session.setPaused(false); session.consume(sample)
        }
        try await session.stop()
        #expect(abs(session.duration - 3) < 0.1)
        let result = AVURLAsset(url: url)
        let audio = try await result.loadTracks(withMediaType: .audio)
        let video = try await result.loadTracks(withMediaType: .video)
        #expect(audio.count == 1 && video.isEmpty)
        #expect(abs(try await result.load(.duration).seconds - 3) < 0.1)
    }
}
