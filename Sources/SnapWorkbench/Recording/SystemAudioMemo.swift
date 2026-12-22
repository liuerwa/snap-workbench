import AppKit
import AVFoundation
import ScreenCaptureKit

/// ScreenCaptureKit delivers PCM audio only. Never register a video output or create a movie.
final class SystemAudioMemo: NSObject, SCStreamOutput, SCStreamDelegate {
    let url: URL
    private let queue = DispatchQueue(label: "SnapWorkbench.system-audio")
    private var file: AVAudioFile?
    private var paused = false
    private var closed = false
    private var failure: Error?
    private var seconds = 0.0
    private let onFailure: @MainActor () -> Void
    @MainActor private var stream: SCStream?
    var duration: Double { queue.sync { seconds } }

    init(url: URL, onFailure: @escaping @MainActor () -> Void) {
        self.url = url; self.onFailure = onFailure
    }
    @MainActor func start() async throws {
        let content = try await ScreenCaptureService.content()
        try Task.checkCancellation()
        guard let display = content.displays.first else { throw RecordingFailure.message("未找到可录音的屏幕。") }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true; config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000; config.channelCount = 2
        config.width = 2; config.height = 2; config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        self.stream = stream
        do { try await stream.startCapture(); try Task.checkCancellation() }
        catch { try? await stop(); throw error }
    }
    func setPaused(_ value: Bool) { queue.sync { paused = value } }
    @MainActor func stop() async throws {
        let capture = stream; stream = nil
        try? await capture?.stopCapture()
        try queue.sync {
            closed = true; file = nil
            if let failure { throw failure }
            guard seconds > 0, try AVAudioFile(forReading: url).length > 0 else {
                throw RecordingFailure.message("没有录到有效声音，请确认系统音频权限与播放状态。")
            }
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.fail(error) }
    }
    private func fail(_ error: Error) {
        guard !closed, failure == nil else { return }
        failure = error
        Task { @MainActor in onFailure() }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        consume(sampleBuffer)
    }
    func consume(_ sampleBuffer: CMSampleBuffer) {
        guard !paused, !closed, failure == nil, sampleBuffer.isValid, sampleBuffer.numSamples > 0 else { return }
        do { try append(sampleBuffer) } catch { fail(error) }
    }
    private func append(_ sample: CMSampleBuffer) throws {
        guard let desc = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc),
              let format = AVAudioFormat(streamDescription: asbd),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples)) else {
            throw RecordingFailure.message("系统音频格式不受支持。")
        }
        buffer.frameLength = buffer.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples), into: buffer.mutableAudioBufferList) == noErr else {
            throw RecordingFailure.message("读取系统音频失败。")
        }
        if file == nil {
            file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: Int(format.channelCount), AVEncoderBitRateKey: 192_000],
                commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        }
        try file?.write(from: buffer)
        seconds += Double(buffer.frameLength) / format.sampleRate
    }
}
