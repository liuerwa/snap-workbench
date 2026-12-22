import AppKit
import AVKit
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

/// Integration: create `RecordingWindowController()` on the main actor.
/// Initialization opens the window and retains its controller until capture/cleanup has ended.
/// Opening a window never starts a capture. Every recording requires an explicit Start action.
@MainActor
final class RecordingWindowController: NSWindowController, NSWindowDelegate {
    private static var openControllers: [UUID: RecordingWindowController] = [:]
    private static var isTerminating = false
    static var hasBusyOperations: Bool { openControllers.values.contains { $0.model.isBusy } }
    private let identifier = UUID()
    private let model = RecordingViewModel()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 860),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "录屏与视频裁剪"
        window.minSize = NSSize(width: 680, height: 720)
        SnapTheme.configure(window)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        model.hostWindow = window
        window.contentViewController = NSHostingController(rootView: RecordingWorkbenchView(model: model))
        window.center()
        // No new recording window may enter retention while termination is awaiting existing ones.
        guard !Self.isTerminating else { model.close {}; return }
        Self.openControllers[identifier] = self
        showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    required init?(coder: NSCoder) { fatalError("Use RecordingWindowController()") }

    /// The app delegate should return .terminateLater, await this method, then reply to termination.
    /// Starts every close before waiting; concurrent calls and windowWillClose share model cleanup.
    /// A cancelled caller still waits for saving: capture must never outlive app termination.
    static func prepareForTermination() async {
        isTerminating = true
        let controllers = Array(openControllers.values)
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            guard !controllers.isEmpty else { continuation.resume(); return }
            var remaining = controllers.count
            for controller in controllers {
                controller.model.close {
                    remaining -= 1
                    if remaining == 0 { continuation.resume() }
                }
            }
        }
        openControllers.removeAll()
    }

    func windowWillClose(_ notification: Notification) {
        let id = identifier
        model.close { Self.openControllers[id] = nil }
    }
}

@MainActor
private final class RecordingViewModel: ObservableObject {
    enum Phase { case idle, loading, preparing, recording, saving, exporting }
    @Published var phase: Phase = .idle
    @Published var tab = 0 {
        didSet {
            guard tab != oldValue, !isBusy, trimURL == nil else { return }
            let trimHint = "点击“选择本地视频…”载入视频，预览后设置起止时间并导出。"
            if tab == 1 { report(trimHint) }
            else if tab == 0, message == trimHint {
                report("点击“读取屏幕与窗口”选择内容；开始录制时选择保存位置。")
            }
        }
    }
    @Published var options = RecordingOptions()
    @Published var displays: [SCDisplay] = []
    @Published var windows: [SCWindow] = []
    @Published var message = "点击“读取屏幕与窗口”选择内容；开始录制时选择保存位置。"
    @Published var isError = false
    @Published var elapsed = 0.0
    @Published var firstFrameReceived = false
    @Published var progress: Float = 0
    @Published var lastOutput: URL?
    @Published var trimURL: URL?
    @Published var trimDuration = 0.0
    @Published var recordingExtension = "mov"
    @Published var gifScale = 0.5
    @Published var gifFPS = 10
    private var floatingPanel: NSPanel?
    @Published var trimStart = "0"
    @Published var trimEnd = "0"
    @Published var player: AVPlayer?
    weak var hostWindow: NSWindow?
    private let session = RecordingSession()
    private let exporter = RecordingVideoExporter()
    private let regionPicker = RecordingRegionPicker()
    private var operation: Task<Void, Never>?
    private var timer: Timer?
    private var startUptime: TimeInterval?
    private var pendingFailure: Error?
    private var activePanel: NSSavePanel?
    private var scopedInput: URL?
    private var closeCompletion = RecordingCloseCompletion()
    private var closing: Bool { closeCompletion.hasStarted }

    var isBusy: Bool { phase != .idle || closing }
    var canStart: Bool {
        guard !isBusy else { return false }
        if options.source == .window { return windows.contains { $0.windowID == options.windowID } }
        return displays.contains { $0.displayID == options.displayID } && (options.source != .region || options.region != nil)
    }
    var canCancel: Bool { phase == .loading || phase == .preparing || phase == .exporting }
    var status: String {
        switch phase {
        case .idle: return "就绪"
        case .loading: return "正在读取…"
        case .preparing: return "正在准备…"
        case .recording: return firstFrameReceived ? "录制中" : "等待首帧…"
        case .saving: return "正在结束采集并保存…"
        case .exporting: return "正在裁剪导出…"
        }
    }

    func displayName(_ display: SCDisplay) -> String {
        let name = RecordingSession.screen(for: display.displayID)?.localizedName ?? "屏幕 \(display.displayID)"
        return "\(name)（\(display.width) × \(display.height)）"
    }
    func windowName(_ window: SCWindow) -> String {
        "\(window.owningApplication?.applicationName ?? "应用") · \(window.title?.isEmpty == false ? window.title! : "无标题窗口")"
    }

    func refresh() {
        guard !isBusy else { return }
        phase = .loading
        operation = Task { [self] in
            defer { operation = nil; if phase == .loading { phase = .idle } }
            do {
                try RecordingSession.requestScreenPermission()
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                updateContent(content)
                report("列表已更新。音频默认关闭；仅在点击“开始录制”后采集。")
            } catch { report(error) }
        }
    }

    private func updateContent(_ content: SCShareableContent) {
        displays = content.displays
        windows = content.windows.filter {
            $0.owningApplication != nil && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier
                && $0.windowLayer == 0 && $0.frame.width >= 4 && $0.frame.height >= 4
        }.sorted { windowName($0).localizedStandardCompare(windowName($1)) == .orderedAscending }
        if !displays.contains(where: { $0.displayID == options.displayID }) {
            options.displayID = displays.first?.displayID ?? 0
            options.region = nil
        }
        if !windows.contains(where: { $0.windowID == options.windowID }) { options.windowID = windows.first?.windowID ?? 0 }
    }

    func selectRegion() {
        guard !isBusy, let screen = RecordingSession.screen(for: options.displayID) else { return }
        phase = .preparing
        hostWindow?.orderOut(nil)
        regionPicker.select(on: screen) { [weak self] rect in
            guard let self else { return }
            if let rect { self.options.region = rect }
            self.phase = .idle
            if !self.closing { self.hostWindow?.makeKeyAndOrderFront(nil) }
            self.report(rect == nil ? "已取消框选，保留原选区。" : "区域已选择，点击“开始录制”启动。")
        }
    }

    func start() {
        guard canStart else { return }
        phase = .preparing
        pendingFailure = nil
        firstFrameReceived = false
        elapsed = 0
        progress = 0
        operation = Task { [self] in
            defer { operation = nil }
            do {
                guard let destination = await savePanel(name: Self.defaultName(prefix: "录屏", extension: recordingExtension), recording: true) else {
                    phase = .idle
                    report("已取消录制。")
                    return
                }
                try Task.checkCancellation()
                try RecordingSession.requestScreenPermission()
                // Refresh immediately before starting so closed windows/disconnected displays fail honestly.
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                try Task.checkCancellation()
                let snapshot = options
                try await session.start(options: snapshot, content: content, destination: destination,
                    onFirstFrame: { [weak self] in
                        Task { @MainActor in
                            guard let self, !self.closing, self.phase == .preparing || self.phase == .recording else { return }
                            self.firstFrameReceived = true
                            self.startUptime = ProcessInfo.processInfo.systemUptime
                        }
                    }, onFailure: { [weak self] error in
                        Task { @MainActor in self?.captureFailed(error) }
                    })
                try Task.checkCancellation()
                if let pendingFailure { throw pendingFailure }
                phase = .recording
                showFloatingPanel()
                report("正在录制；点击“停止并保存”结束。关闭此窗口也会停止并保存。")
                startTimer()
            } catch {
                await session.abort()
                phase = .idle
                report(error)
            }
        }
    }

    private func showFloatingPanel() {
        let screen = RecordingSession.screen(for: options.displayID) ?? NSScreen.underMouse
        let frame = screen.visibleFrame
        let panel = NSPanel(contentRect: CGRect(x: frame.midX - 123, y: frame.maxY - 66, width: 246, height: 46),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isFloatingPanel = true; panel.level = .floating; panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear; panel.isOpaque = false
        panel.contentView = NSHostingView(rootView: FloatingRecorder(model: self))
        panel.orderFrontRegardless(); floatingPanel = panel
    }
    private func captureFailed(_ error: Error) {
        pendingFailure = error
        if phase == .recording { stop() }
    }

    func stop() {
        guard phase == .recording else { return }
        floatingPanel?.orderOut(nil); floatingPanel = nil
        phase = .saving
        operation = Task { [self] in
            defer { operation = nil; timer?.invalidate(); timer = nil; phase = .idle; startUptime = nil }
            do {
                let url = try await session.stop()
                lastOutput = url
                report("录制已保存：\(url.path)")
            } catch { report(error) }
        }
    }

    func chooseVideo() {
        guard !isBusy else { return }
        phase = .loading
        operation = Task { [self] in
            defer { operation = nil; phase = .idle }
            let panel = NSOpenPanel()
            panel.title = "选择要裁剪的本地视频"
            panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie]
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            activePanel = panel
            let response = await present(panel)
            activePanel = nil
            guard response == .OK, let url = panel.url else { report("已取消选择视频。"); return }
            let scoped = url.startAccessingSecurityScopedResource()
            do {
                try Task.checkCancellation()
                let duration = try await RecordingVideoExporter.validate(url)
                try Task.checkCancellation()
                player?.pause()
                player?.replaceCurrentItem(with: nil)
                scopedInput?.stopAccessingSecurityScopedResource()
                scopedInput = scoped ? url : nil
                trimURL = url
                trimDuration = duration
                trimStart = "0"
                trimEnd = String(duration)
                player = AVPlayer(url: url)
                report("视频已载入。时间可输入秒数、分:秒或时:分:秒，支持小数。")
            } catch {
                if scoped { url.stopAccessingSecurityScopedResource() }
                report(error)
            }
        }
    }

    func exportTrim(gif: Bool = false) {
        guard !isBusy, let source = trimURL else { return }
        let range: RecordingTrimRange
        do {
            guard let start = RecordingTrimRange.parse(trimStart), let end = RecordingTrimRange.parse(trimEnd) else {
                throw RecordingFailure.message("请输入有效时间，例如 12.5、01:20 或 00:01:20.5。")
            }
            range = try RecordingTrimRange(start: start, end: end, assetDuration: trimDuration)
        } catch { report(error); return }
        phase = .exporting
        progress = 0
        player?.pause()
        if !gif { startTimer() }
        operation = Task { [self] in
            defer { operation = nil; timer?.invalidate(); timer = nil; phase = .idle }
            do {
                guard let destination = await savePanel(name: source.deletingPathExtension().lastPathComponent + (gif ? "-裁剪.gif" : "-裁剪.mov"), recording: false, gif: gif) else {
                    report("已取消裁剪导出。")
                    return
                }
                try Task.checkCancellation()
                let scoped = destination.startAccessingSecurityScopedResource()
                defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
                if gif {
                    try await GIFExporter.export(source: source, destination: destination, range: range, scale: gifScale, fps: gifFPS) { [weak self] in self?.progress = $0 }
                } else { try await exporter.trim(source: source, destination: destination, range: range) }
                lastOutput = destination
                report("裁剪已导出：\(destination.path)")
            } catch { report(error) }
        }
    }

    func seekToStart() {
        guard let seconds = RecordingTrimRange.parse(trimStart), seconds <= trimDuration else { return }
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func cancel() {
        activePanel?.cancel(nil)
        regionPicker.cancel()
        operation?.cancel()
        exporter.cancel()
    }

    func close(completion: @escaping () -> Void) {
        // Every caller registers first; only the first starts work. After completion, callers
        // are resumed synchronously. MainActor serialization prevents missed callbacks.
        guard closeCompletion.begin(completion) else { return }
        if phase == .recording { stop() }
        else if phase != .saving { cancel() }
        let pending = operation
        Task { [self] in
            await pending?.value
            // start() also aborts on cancellation; this is a final idempotent safety net.
            if session.isActive {
                do { _ = try await session.stop() } catch { report(error) }
            } else { await session.abort() }
            timer?.invalidate()
            timer = nil
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            scopedInput?.stopAccessingSecurityScopedResource()
            scopedInput = nil
            closeCompletion.finish()
        }
    }

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.phase == .recording, let start = self.startUptime {
                    self.elapsed = max(0, ProcessInfo.processInfo.systemUptime - start)
                }
                self.progress = self.phase == .exporting ? self.exporter.progress : self.session.exportProgress
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func savePanel(name: String, recording: Bool, gif: Bool = false) async -> URL? {
        let panel = NSSavePanel()
        panel.title = recording ? "选择录制保存位置" : "导出裁剪视频"
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = gif ? [.gif] : recording ? (recordingExtension == "mov" ? [.quickTimeMovie] : [.mpeg4Movie]) : [.quickTimeMovie, .mpeg4Movie]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        activePanel = panel
        let response = await present(panel)
        activePanel = nil
        return response == .OK ? panel.url : nil
    }

    private func present(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            if let hostWindow, hostWindow.isVisible {
                panel.beginSheetModal(for: hostWindow) { continuation.resume(returning: $0) }
            } else { panel.begin { continuation.resume(returning: $0) } }
        }
    }

    private static func defaultName(prefix: String, extension ext: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(prefix)-\(formatter.string(from: Date())).\(ext)"
    }
    private func report(_ value: String) { message = value; isError = false }
    private func report(_ error: Error) {
        if error is CancellationError || (error as NSError).code == NSUserCancelledError {
            report("操作已取消，未生成新文件。")
        } else {
            message = error.localizedDescription
            isError = true
            // A closed window must not hide a failed recording behind a success notification.
            if closing {
                let alert = NSAlert()
                alert.messageText = "视频未保存"
                alert.informativeText = message
                alert.alertStyle = .warning
                alert.addButton(withTitle: "知道了")
                alert.runModal()
            }
        }
    }
}

@MainActor
private struct RecordingWorkbenchView: View {
    @ObservedObject var model: RecordingViewModel

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 22) {
                HStack(spacing: 14) {
                    Image(systemName: "record.circle")
                        .font(.system(size: 25, weight: .medium))
                        .foregroundStyle(SnapTheme.accent)
                        .frame(width: 52, height: 52)
                        .background(SnapTheme.accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 13))
                    VStack(alignment: .leading, spacing: 5) {
                        Text("录屏与视频裁剪").font(.system(size: 23, weight: .semibold))
                        Text("录制屏幕内容，或精确裁剪本地视频。")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Picker("功能", selection: $model.tab) {
                    Text("录制屏幕").tag(0)
                    Text("本地视频裁剪").tag(1)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)
                .disabled(model.isBusy)
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 22)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if model.tab == 0 { recordingControls } else { trimmingControls }
                    statusPanel
                }
                .frame(maxWidth: 780)
                .frame(maxWidth: .infinity)
                .padding(28)
            }
        }
        .frame(minWidth: 640, minHeight: 660)
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(SnapTheme.accent)
        .controlSize(.large)
        .groupBoxStyle(SnapGroupBoxStyle())
    }

    private var statusPanel: some View {
        GroupBox("状态与输出") {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(model.isError || model.phase == .recording ? Color.red : SnapTheme.accent)
                        .frame(width: 8, height: 8)
                    Text(model.status).font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if model.phase == .recording || model.phase == .saving {
                        Text(RecordingTime.label(model.elapsed))
                            .font(.system(.body, design: .monospaced)).monospacedDigit()
                    }
                    if model.canCancel { Button("取消操作") { model.cancel() } }
                }
                if model.phase == .saving || model.phase == .exporting {
                    if model.progress > 0 { ProgressView(value: Double(model.progress)) }
                    else { ProgressView().controlSize(.small) }
                }
                Text(model.message).font(.callout).textSelection(.enabled)
                    .foregroundStyle(model.isError ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let output = model.lastOutput {
                    Divider()
                    HStack(spacing: 12) {
                        Button { NSWorkspace.shared.open(output) } label: {
                            Label("播放上次输出", systemImage: "play.circle")
                        }
                        Button { NSWorkspace.shared.activateFileViewerSelecting([output]) } label: {
                            Label("在访达中显示", systemImage: "folder")
                        }
                        Spacer()
                    }
                }
            }
        }
    }

    private var recordingControls: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox("录制内容") {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("屏幕与窗口").font(.body.weight(.medium))
                            Text("首次使用需允许屏幕录制权限")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("读取屏幕与窗口") { model.refresh() }
                    }
                    Divider()
                    Picker("录制方式", selection: $model.options.source) {
                        ForEach(RecordingSource.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    if model.options.source == .window {
                        Picker("目标窗口", selection: $model.options.windowID) {
                            Text("请选择窗口").tag(CGWindowID(0))
                            ForEach(model.windows, id: \.windowID) { Text(model.windowName($0)).tag($0.windowID) }
                        }.frame(maxWidth: .infinity)
                    } else {
                        Picker("目标屏幕", selection: $model.options.displayID) {
                            Text("请选择屏幕").tag(CGDirectDisplayID(0))
                            ForEach(model.displays, id: \.displayID) { Text(model.displayName($0)).tag($0.displayID) }
                        }
                        .frame(maxWidth: .infinity)
                        .onChange(of: model.options.displayID) { _, _ in model.options.region = nil }
                    }
                    if model.options.source == .region {
                        HStack(spacing: 12) {
                            Button("拖拽框选区域…") { model.selectRegion() }.disabled(model.options.displayID == 0)
                            Spacer()
                            if let rect = model.options.region {
                                Text("\(Int(rect.width)) × \(Int(rect.height)) 点").monospacedDigit()
                            } else { Text("尚未选择区域").foregroundStyle(.secondary) }
                        }
                        Text("在所选屏幕拖拽框选，松开确认，Esc 取消。区域限制在一块屏幕内。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }.disabled(model.isBusy)

            GroupBox("画面与声音") {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 24) {
                        Picker("帧率", selection: $model.options.fps) {
                            ForEach([15, 24, 30, 60], id: \.self) { Text("\($0) FPS").tag($0) }
                        }
                        Picker("质量", selection: $model.options.quality) {
                            ForEach(RecordingQuality.allCases) { Text($0.rawValue).tag($0) }
                        }
                    }
                    Divider()
                    Picker("录制格式", selection: $model.recordingExtension) {
                        Text("MOV").tag("mov"); Text("MP4").tag("mp4")
                    }.pickerStyle(.segmented).frame(width: 220)
                    Toggle("显示鼠标光标", isOn: $model.options.showsCursor)
                    if #available(macOS 15, *) { Toggle("显示鼠标点击效果", isOn: $model.options.showClicks) }
                    Toggle("录制系统音频", isOn: $model.options.systemAudio)
                    Toggle("录制麦克风（需单独授权）", isOn: $model.options.microphone)
                    Text("默认音频关闭。本应用的画面与声音会被排除。质量对应最长边上限 1280 / 1920 / 3840 像素，保存为 H.264 MOV / MP4。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .toggleStyle(.switch)
            }.disabled(model.isBusy)

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Spacer()
                    Button("停止并保存") { model.stop() }.disabled(model.phase != .recording)
                    Button { model.start() } label: {
                        Label("开始录制", systemImage: "record.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canStart)
                }
                Text("每次录制均需手动开始。关闭窗口会停止并保存；开始前取消则不会采集。")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var trimmingControls: some View {
        VStack(alignment: .leading, spacing: 20) {
            GroupBox("本地视频") {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(model.trimURL?.lastPathComponent ?? "选择要裁剪的视频")
                                .font(.body.weight(.medium)).textSelection(.enabled)
                                .lineLimit(2).truncationMode(.middle)
                            if model.trimURL != nil {
                                Text("总时长：\(RecordingTime.label(model.trimDuration))（\(model.trimDuration, specifier: "%.3f") 秒）")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Text("支持 MOV、MP4 等本机可解码视频")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("选择本地视频…") { model.chooseVideo() }.disabled(model.isBusy)
                    }
                    if model.trimURL != nil {
                        if let player = model.player {
                            RecordingPlayerView(player: player)
                                .frame(height: 230)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    } else {
                        Divider()
                        VStack(spacing: 12) {
                            Image(systemName: "film")
                                .font(.system(size: 34, weight: .light))
                                .foregroundStyle(SnapTheme.accent)
                            Text("载入视频后即可预览和裁剪")
                                .font(.body.weight(.medium))
                            Text("设置起止时间，精确导出所需片段。")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 180)
                    }
                }
            }
            if model.trimURL != nil {
                GroupBox("裁剪时间") {
                    VStack(alignment: .leading, spacing: 18) {
                        timeControl("起点", text: $model.trimStart)
                        Divider()
                        timeControl("终点", text: $model.trimEnd)
                        HStack {
                            Picker("GIF 缩放", selection: $model.gifScale) {
                                ForEach([0.25, 0.5, 0.75, 1.0], id: \.self) { Text("\(Int($0 * 100))%") }
                            }
                            Picker("帧率", selection: $model.gifFPS) {
                                ForEach([5, 10, 15, 20], id: \.self) { Text("\($0) FPS") }
                            }
                            Button("导出 GIF…") { model.exportTrim(gif: true) }.help("最多 600 帧，最长边 1920 像素")
                        }
                        Text("支持秒数、分:秒、时:分:秒，可输入小数。导出会重新编码以精确裁剪，原视频保留。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 12) {
                            Spacer()
                            Button("预览起点") { model.seekToStart() }
                            Button("导出裁剪视频…") { model.exportTrim() }.buttonStyle(.borderedProminent)
                        }
                    }
                }.disabled(model.isBusy)
            }
        }
    }

    private func timeControl(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 16) {
                Text(title).font(.body.weight(.medium))
                Spacer()
                TextField("秒数或时:分:秒", text: text)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .frame(width: 210)
                    .accessibilityLabel(title)
            }
            if model.trimDuration > 0 {
                Slider(value: Binding(get: {
                    min(model.trimDuration, max(0, RecordingTrimRange.parse(text.wrappedValue) ?? 0))
                }, set: { text.wrappedValue = String(format: "%.6f", $0) }), in: 0...model.trimDuration)
                    .accessibilityLabel(title)
            }
        }
    }
}

@MainActor
private struct RecordingPlayerView: NSViewRepresentable {
    let player: AVPlayer
    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }
    func updateNSView(_ view: AVPlayerView, context: Context) { if view.player !== player { view.player = player } }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) { view.player = nil }
}

private struct FloatingRecorder: View {
    @ObservedObject var model: RecordingViewModel
    var body: some View {
        HStack(spacing: 12) {
            Circle().fill(.red).frame(width: 9, height: 9)
            Text(String(format: "%02d:%02d", Int(model.elapsed) / 60, Int(model.elapsed) % 60)).monospacedDigit()
            Button { model.hostWindow?.makeKeyAndOrderFront(nil) } label: { Image(systemName: "macwindow") }.help("显示录屏窗口")
            Button("停止并保存") { model.stop() }.buttonStyle(.borderedProminent).tint(.red)
        }.frame(width: 246, height: 46).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }
}
