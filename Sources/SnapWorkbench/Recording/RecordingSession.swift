import AppKit
import AVFoundation
import ScreenCaptureKit

@MainActor
final class RecordingSession {
    private var stream: SCStream?
    private var writer: RecordingWriter?
    private var transaction: RecordingFileTransaction?
    private var scopedURL: URL?
    private let exporter = RecordingVideoExporter()
    private var mixAudio = false
    private(set) var isActive = false
    private var stopping = false
    var exportProgress: Float { exporter.progress }

    static func screen(for id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
    }

    static func requestScreenPermission() throws {
        if CGPreflightScreenCaptureAccess() { return }
        guard CGRequestScreenCaptureAccess() else {
            throw RecordingFailure.message("需要屏幕录制权限。请在“系统设置 → 隐私与安全性 → 屏幕与系统音频录制”中允许本应用，必要时退出并重开应用后刷新列表。")
        }
    }

    static func requestMicrophonePermission() async throws {
        // Requesting audio permission without this usage string terminates a packaged macOS app.
        guard let description = Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") as? String,
              !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RecordingFailure.message("当前应用尚未配置 NSMicrophoneUsageDescription，不能安全请求麦克风权限。请先关闭麦克风选项，或由集成方补充应用 Info.plist。")
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return
        case .notDetermined:
            if await AVCaptureDevice.requestAccess(for: .audio) { return }
        default: break
        }
        throw RecordingFailure.message("麦克风权限未获允许。请在“系统设置 → 隐私与安全性 → 麦克风”中允许本应用，或关闭麦克风选项。")
    }

    func start(options: RecordingOptions, content: SCShareableContent, destination: URL,
               onFirstFrame: @escaping () -> Void, onFailure: @escaping (Error) -> Void) async throws {
        guard !isActive, writer == nil, !stopping else { throw RecordingFailure.message("已有录制正在进行或保存。") }
        guard [15, 24, 30, 60].contains(options.fps) else { throw RecordingFailure.message("不支持的帧率。") }
        try Self.requestScreenPermission()
        if options.microphone { try await Self.requestMicrophonePermission() }
        try Task.checkCancellation()
        let filter: SCContentFilter
        let size: CGSize
        let scale: CGFloat
        let configuration = SCStreamConfiguration()
        if options.source == .window {
            guard let window = content.windows.first(where: { $0.windowID == options.windowID }),
                  let owner = window.owningApplication, owner.processID != ProcessInfo.processInfo.processIdentifier else {
                throw RecordingFailure.message("所选窗口已关闭或属于本应用，请刷新后重新选择。")
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            size = filter.contentRect.size
            scale = CGFloat(filter.pointPixelScale)
            configuration.ignoreShadowsSingleWindow = true
        } else {
            guard let display = content.displays.first(where: { $0.displayID == options.displayID }),
                  let screen = Self.screen(for: display.displayID) else {
                throw RecordingFailure.message("所选屏幕已断开，请刷新后重试。")
            }
            let ownApps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            // Excluding the application also excludes windows opened after capture begins.
            guard !ownApps.isEmpty else { throw RecordingFailure.message("无法建立本应用排除规则，请刷新后重试。") }
            filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
            scale = screen.backingScaleFactor
            if options.source == .region {
                guard let region = options.region else { throw RecordingFailure.message("请先框选录制区域。") }
                let crop = try RecordingGeometry.sourceRect(globalRegion: region, screenFrame: screen.frame)
                configuration.sourceRect = crop
                size = crop.size
            } else { size = filter.contentRect.size }
        }
        let dimensions = try RecordingGeometry.outputSize(points: size, scale: scale,
                                                          maximumDimension: options.quality.maximumDimension)
        configuration.width = dimensions.width
        configuration.height = dimensions.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(options.fps))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = options.showsCursor
        if #available(macOS 15, *) { configuration.showMouseClicks = options.showClicks }
        configuration.queueDepth = 5
        configuration.scalesToFit = true
        configuration.capturesAudio = options.systemAudio
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.shouldBeOpaque = true
        scopedURL = destination.startAccessingSecurityScopedResource() ? destination : nil
        mixAudio = options.systemAudio && options.microphone
        do {
            let transaction = try RecordingFileTransaction(destination: destination)
            self.transaction = transaction
            let writer = try RecordingWriter(url: transaction.staging, width: dimensions.width, height: dimensions.height,
                                             options: options, onFirstFrame: onFirstFrame, onFailure: onFailure)
            self.writer = writer
            let stream = SCStream(filter: filter, configuration: configuration, delegate: writer)
            self.stream = stream
            try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.sampleQueue)
            if options.systemAudio { try stream.addStreamOutput(writer, type: .audio, sampleHandlerQueue: writer.sampleQueue) }
            try await writer.prepare()
            try Task.checkCancellation()
            try await stream.startCapture()
            isActive = true
            try Task.checkCancellation()
            writer.armFirstFrameTimeout()
        } catch {
            // startCapture can partially succeed before throwing/cancellation.
            if let stream = self.stream { try? await stream.stopCapture() }
            await self.writer?.abort()
            cleanup()
            throw error
        }
    }

    func stop() async throws -> URL {
        guard !stopping, let stream, let writer, let transaction else {
            throw RecordingFailure.message("当前没有可停止的录制。")
        }
        stopping = true
        isActive = false
        defer { cleanup() }
        var stopError: Error?
        do { try await stream.stopCapture() } catch { stopError = error }
        // Even if SCK stop fails, release microphone and finish/cancel the writer.
        do { try await writer.finish() }
        catch { throw error }
        if let stopError { throw RecordingFailure.message("停止采集失败，录制未保存：\(stopError.localizedDescription)") }
        _ = try await RecordingVideoExporter.validate(transaction.staging)
        try Task.checkCancellation()
        if mixAudio {
            let mixed = transaction.staging.deletingLastPathComponent()
                .appendingPathComponent(".snap-mixed-\(UUID().uuidString).\(transaction.destination.pathExtension)")
            defer { try? FileManager.default.removeItem(at: mixed) }
            try await exporter.export(asset: AVURLAsset(url: transaction.staging), to: mixed)
            try FileManager.default.removeItem(at: transaction.staging)
            try FileManager.default.moveItem(at: mixed, to: transaction.staging)
        }
        try Task.checkCancellation()
        try transaction.commit()
        return transaction.destination
    }

    func abort() async {
        if let stream { try? await stream.stopCapture() }
        await writer?.abort()
        cleanup()
    }

    private func cleanup() {
        stream = nil
        writer = nil
        transaction?.discard()
        transaction = nil
        scopedURL?.stopAccessingSecurityScopedResource()
        scopedURL = nil
        isActive = false
        stopping = false
    }
}
