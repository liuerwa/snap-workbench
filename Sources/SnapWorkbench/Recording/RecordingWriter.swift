import AVFoundation
import ScreenCaptureKit

/// All writer, microphone, and sample state is confined to sampleQueue.
/// The SCStreamDelegate callback can arrive on any queue and is forwarded there.
/// @unchecked Sendable is justified by sampleQueue confinement: initialization finishes before
/// publication; every mutable property and AVCapture/AVAssetWriter operation then runs on that
/// queue. AVFoundation's finish callback only reads the writer's terminal status/error. UI callbacks
/// only enqueue MainActor tasks and never read sample state on another executor.
final class RecordingWriter: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    let sampleQueue = DispatchQueue(label: "SnapWorkbench.Recording.samples", qos: .userInitiated)
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let systemAudio: AVAssetWriterInput?
    private let microphone: AVAssetWriterInput?
    private let fps: Int
    private let onFailure: (Error) -> Void
    private let onFirstFrame: () -> Void
    private var timeline = RecordingTimeline()
    private var failure: Error?
    private var finishing = false
    private var videoCount = 0
    private var microphoneCount = 0
    private var lastVideo: CMSampleBuffer?
    private var lastVideoPTS: CMTime?
    private var microphoneSession: AVCaptureSession?
    private var microphoneClock: CMClock?
    private var observers: [NSObjectProtocol] = []

    init(url: URL, width: Int, height: Int, options: RecordingOptions,
         onFirstFrame: @escaping () -> Void, onFailure: @escaping (Error) -> Void) throws {
        fps = options.fps
        self.onFirstFrame = onFirstFrame
        self.onFailure = onFailure
        writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: options.quality.bitRate(width: width, height: height, fps: options.fps),
                AVVideoExpectedSourceFrameRateKey: options.fps,
                AVVideoMaxKeyFrameIntervalKey: options.fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        func audioInput(channels: Int) -> AVAssetWriterInput {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: channels == 1 ? 96_000 : 192_000
            ])
            input.expectsMediaDataInRealTime = true
            return input
        }
        systemAudio = options.systemAudio ? audioInput(channels: 2) : nil
        microphone = options.microphone ? audioInput(channels: 1) : nil
        super.init()
        video.expectsMediaDataInRealTime = true
        for input in [video, systemAudio, microphone].compactMap({ $0 }) {
            guard writer.canAdd(input) else { throw RecordingFailure.message("当前设备无法配置视频或音频编码器。") }
            writer.add(input)
        }
    }

    func prepare() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sampleQueue.async {
                do {
                    guard self.writer.startWriting() else {
                        throw self.writer.error ?? RecordingFailure.message("无法开始写入，请检查磁盘空间与目录权限。")
                    }
                    if self.microphone != nil { try self.startMicrophone() }
                    if let failure = self.failure { throw failure }
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func armFirstFrameTimeout() {
        sampleQueue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, !self.finishing, self.videoCount == 0 else { return }
            self.fail(RecordingFailure.message("10 秒内未收到有效画面。请检查录屏权限及所选窗口是否仍存在。"))
        }
    }

    private func startMicrophone() throws {
        guard let device = AVCaptureDevice.default(for: .audio) else {
            throw RecordingFailure.message("未找到可用麦克风，请连接设备或关闭麦克风选项。")
        }
        let session = AVCaptureSession()
        microphoneSession = session
        session.beginConfiguration()
        let input: AVCaptureDeviceInput
        do { input = try AVCaptureDeviceInput(device: device) }
        catch { session.commitConfiguration(); throw error }
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000,
                                AVNumberOfChannelsKey: 1]
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw RecordingFailure.message("麦克风无法启动，可能正在被其他应用独占。")
        }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: sampleQueue)
        session.commitConfiguration()
        for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: session, queue: nil) { [weak self] notification in
                let error = notification.userInfo?[AVCaptureSessionErrorKey] as? Error
                    ?? RecordingFailure.message("麦克风采集中断，请检查设备后重新录制。")
                self?.sampleQueue.async { [weak self] in self?.fail(error) }
            })
        }
        // startRunning/stopRunning must never block the main actor.
        session.startRunning()
        microphoneClock = session.synchronizationClock
        guard session.isRunning, microphoneClock != nil else {
            throw RecordingFailure.message("麦克风未能进入采集状态，未开始录制。")
        }
    }

    private func stopMicrophone() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        if let session = microphoneSession {
            session.outputs.compactMap { $0 as? AVCaptureAudioDataOutput }
                .forEach { $0.setSampleBufferDelegate(nil, queue: nil) }
            if session.isRunning { session.stopRunning() }
            session.inputs.forEach(session.removeInput)
            session.outputs.forEach(session.removeOutput)
        }
        microphoneSession = nil
        microphoneClock = nil
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        sampleQueue.async { [weak self] in
            guard let self, !self.finishing else { return }
            self.fail(error)
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !finishing, failure == nil, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        switch type {
        case .screen:
            guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int,
                  SCFrameStatus(rawValue: raw) == .complete,
                  CMSampleBufferGetImageBuffer(sampleBuffer) != nil else { return }
            appendVideo(sampleBuffer)
        case .audio:
            if let systemAudio { append(sampleBuffer, to: systemAudio, track: 1) }
        default: break
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard !finishing, failure == nil, let microphone, let microphoneClock,
              sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        // AVCaptureSession's clock is converted explicitly to SCK's host-clock timebase.
        do {
            let sample = try copyTiming(sampleBuffer) { time in
                time.isNumeric ? CMSyncConvertTime(time, from: microphoneClock, to: CMClockGetHostTimeClock()) : time
            }
            if append(sample, to: microphone, track: 2) { microphoneCount += 1 }
        } catch { fail(error) }
    }

    private func appendVideo(_ sample: CMSampleBuffer) {
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isNumeric else { return }
        if writer.status == .failed { fail(writer.error ?? RecordingFailure.message("视频写入失败。")); return }
        guard video.isReadyForMoreMediaData else { return }
        if timeline.origin == nil {
            guard timeline.begin(at: pts) else { return }
            writer.startSession(atSourceTime: pts)
        }
        if append(sample, to: video, track: 0) {
            lastVideo = sample
            lastVideoPTS = pts
            videoCount += 1
            if videoCount == 1 { onFirstFrame() }
        }
    }

    @discardableResult
    private func append(_ sample: CMSampleBuffer, to input: AVAssetWriterInput, track: Int) -> Bool {
        if writer.status == .failed { fail(writer.error ?? RecordingFailure.message("磁盘写入失败。")); return false }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard failure == nil, writer.status == .writing, timeline.accepts(pts, track: track),
              input.isReadyForMoreMediaData else { return false }
        guard input.append(sample) else {
            fail(writer.error ?? RecordingFailure.message("编码器拒绝数据，录制文件未保存。"))
            return false
        }
        timeline.didAppend(pts, track: track)
        return true
    }

    private func fail(_ error: Error) {
        guard failure == nil, !finishing else { return }
        failure = error
        onFailure(error)
    }

    /// Captures stop time before stopping hardware, preserving a still screen's full duration.
    func finish() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            sampleQueue.async {
                let end = CMClockGetTime(CMClockGetHostTimeClock())
                self.stopMicrophone()
                if self.finishing { continuation.resume(throwing: RecordingFailure.message("录制已结束。")); return }
                self.finishing = true
                if let failure = self.failure {
                    self.writer.cancelWriting()
                    self.lastVideo = nil
                    continuation.resume(throwing: failure)
                    return
                }
                guard self.videoCount > 0, let origin = self.timeline.origin else {
                    self.writer.cancelWriting()
                    continuation.resume(throwing: RecordingFailure.message("未收到有效视频帧，没有生成录制文件。"))
                    return
                }
                guard self.microphone == nil || self.microphoneCount > 0 else {
                    self.writer.cancelWriting()
                    self.lastVideo = nil
                    continuation.resume(throwing: RecordingFailure.message("麦克风未提供音频数据，录制未保存。"))
                    return
                }
                // Static SCK scenes produce no new complete frames. Add a final held frame.
                let finalPTS = CMTimeSubtract(end, CMTime(value: 1, timescale: CMTimeScale(self.fps)))
                if let sample = self.lastVideo, let previous = self.lastVideoPTS,
                   CMTimeCompare(finalPTS, previous) > 0, self.video.isReadyForMoreMediaData {
                    do {
                        let delta = CMTimeSubtract(finalPTS, CMSampleBufferGetPresentationTimeStamp(sample))
                        let tail = try self.copyTiming(sample) { time in time.isNumeric ? CMTimeAdd(time, delta) : time }
                        guard self.video.append(tail) else { throw self.writer.error ?? RecordingFailure.message("末帧写入失败。") }
                    } catch {
                        self.writer.cancelWriting()
                        self.lastVideo = nil
                        continuation.resume(throwing: error)
                        return
                    }
                }
                self.lastVideo = nil
                let safeEnd = CMTimeMaximum(end, CMTimeAdd(origin, CMTime(value: 1, timescale: CMTimeScale(self.fps))))
                self.writer.endSession(atSourceTime: safeEnd)
                [self.video, self.systemAudio, self.microphone].compactMap { $0 }.forEach { $0.markAsFinished() }
                self.writer.finishWriting {
                    if self.writer.status == .completed { continuation.resume() }
                    else { continuation.resume(throwing: self.writer.error ?? RecordingFailure.message("视频封装失败，请检查磁盘空间。")) }
                }
            }
        }
    }

    func abort() async {
        await withCheckedContinuation { continuation in
            sampleQueue.async {
                self.finishing = true
                self.stopMicrophone()
                if self.writer.status == .writing || self.writer.status == .unknown { self.writer.cancelWriting() }
                self.lastVideo = nil
                continuation.resume()
            }
        }
    }

    private func copyTiming(_ sample: CMSampleBuffer, transform: (CMTime) -> CMTime) throws -> CMSampleBuffer {
        var count = 0
        var status = CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        guard status == noErr, count > 0 else { throw RecordingFailure.message("无法读取音视频时间戳。") }
        var timings = Array(repeating: CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .invalid, decodeTimeStamp: .invalid), count: count)
        status = CMSampleBufferGetSampleTimingInfoArray(sample, entryCount: count, arrayToFill: &timings, entriesNeededOut: &count)
        guard status == noErr else { throw RecordingFailure.message("无法转换音视频时间戳。") }
        for index in timings.indices {
            timings[index].presentationTimeStamp = transform(timings[index].presentationTimeStamp)
            timings[index].decodeTimeStamp = transform(timings[index].decodeTimeStamp)
        }
        var result: CMSampleBuffer?
        status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample,
                                                      sampleTimingEntryCount: count, sampleTimingArray: &timings,
                                                      sampleBufferOut: &result)
        guard status == noErr, let result else { throw RecordingFailure.message("创建音视频时间戳副本失败。") }
        return result
    }
}
