import AppKit
import AVFoundation
import SwiftUI

/// Audio-only recording. System audio and microphone are separate, explicit sources.
@MainActor
final class AudioMemoController: NSWindowController, NSWindowDelegate {
    static let shared = AudioMemoController()
    private let session = AudioMemoSession()
    var isBusy: Bool { session.phase != .ready }
    private init() {
        let panel = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 420, height: 296),
                             styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        panel.title = "录音"
        panel.isReleasedWhenClosed = false
        super.init(window: panel)
        panel.contentView = NSHostingView(rootView: AudioMemoView(session: session))
        panel.delegate = self
        panel.center()
    }
    required init?(coder: NSCoder) { nil }
    func windowWillClose(_ notification: Notification) { stop() }
    func stop() { session.stop() }
    func finishForTermination() async { session.stop(); await session.pending?.value }
}

@MainActor
private final class AudioMemoSession: NSObject, ObservableObject, AVAudioRecorderDelegate {
    enum Phase { case ready, requesting, recording, paused, saving }
    @Published private(set) var phase = Phase.ready
    @Published private(set) var status = "选择文件夹后开始录音，自动保存为 M4A。"
    @Published private(set) var savedFile: URL?
    @Published var useSystem = false
    private var system: SystemAudioMemo?
    private(set) var pending: Task<Void, Never>?
    private var recorder: AVAudioRecorder?
    private var request: UUID?
    var duration: String {
        let seconds = Int(system?.duration ?? recorder?.currentTime ?? 0)
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
    func start() {
        guard phase == .ready else { return }
        let panel = NSOpenPanel()
        panel.prompt = "在此录音"; panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        let id = UUID()
        request = id; phase = .requesting
        let url = directory.appendingPathComponent("录音-\(ImageFileService.timestamp())-\(id.uuidString.prefix(6)).m4a")
        if useSystem {
            status = "正在获取系统音频权限…"
            let memo = SystemAudioMemo(url: url) { [weak self] in if self?.request == id { self?.stop() } }
            pending = Task {
                do {
                    try await memo.start()
                    guard request == id else { try? await memo.stop(); phase = .ready; return }
                    system = memo; savedFile = nil; phase = .recording
                    status = "录制系统声音中 · 关闭窗口将停止并保存"
                } catch { phase = .ready; status = error.localizedDescription; request = nil }
            }
            return
        }
        status = "正在请求麦克风权限…"
        Task { [weak self] in
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard let self, request == id else { return }
            request = nil
            guard granted else { phase = .ready; status = "请在系统设置中允许使用麦克风后重试。"; return }
            do {
                let audio = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000])
                audio.delegate = self
                guard audio.record() else { throw AppError.message("录音启动失败，请检查麦克风及文件夹写入权限。") }
                recorder = audio; savedFile = nil; phase = .recording; status = "正在录音 · 关闭窗口将停止并保存"
            } catch { phase = .ready; status = error.localizedDescription }
        }
    }
    func togglePause() {
        if let system {
            let pause = phase == .recording
            system.setPaused(pause); phase = pause ? .paused : .recording
            status = pause ? "已暂停" : "录制系统声音中 · 关闭窗口将停止并保存"
            return
        }
        guard let recorder else { return }
        if phase == .recording { recorder.pause(); phase = .paused; status = "已暂停" }
        else if recorder.record() { phase = .recording; status = "正在录音 · 关闭窗口将停止并保存" }
        else { status = "无法继续录音，请停止并保存。" }
    }
    func stop() {
        guard phase != .saving else { return }
        request = nil
        if phase == .requesting && useSystem { pending?.cancel(); return }
        if let memo = system {
            system = nil; phase = .saving; status = "正在保存…"
            pending = Task {
                do {
                    try await memo.stop(); savedFile = memo.url; status = "已保存：" + memo.url.lastPathComponent
                } catch { status = error.localizedDescription }
                phase = .ready
            }
            return
        }
        phase = .ready
        guard let recorder else { status = savedFile?.lastPathComponent ?? "选择文件夹后开始录音，自动保存为 M4A。"; return }
        recorder.delegate = nil; recorder.stop()
        complete(recorder, success: true)
    }
    private func complete(_ audio: AVAudioRecorder, success: Bool) {
        guard audio === recorder else { return }
        recorder = nil; phase = .ready
        if success, let file = try? AVAudioFile(forReading: audio.url), file.length > 0 {
            savedFile = audio.url; status = "已保存：" + audio.url.lastPathComponent
        } else { status = "录音未正常完成，请检查保存目录和磁盘空间。" }
    }
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in self.complete(recorder, success: flag) }
    }
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor in self.complete(recorder, success: false) }
    }
}

private struct AudioMemoView: View {
    @ObservedObject var session: AudioMemoSession
    var body: some View {
        VStack(spacing: 16) {
            Picker("音源", selection: $session.useSystem) {
                Text("麦克风").tag(false); Text("系统内部声音").tag(true)
            }.labelsHidden().pickerStyle(.segmented).disabled(session.phase != .ready)
            Image(systemName: "waveform").font(.system(size: 32)).foregroundStyle(session.phase == .recording ? .red : .secondary)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                Text(session.duration).font(.system(size: 32, weight: .medium, design: .monospaced))
            }
            Text(session.status).foregroundStyle(.secondary).font(.callout).multilineTextAlignment(.center)
            HStack {
                if session.phase == .recording || session.phase == .paused {
                    Button(session.phase == .paused ? "继续" : "暂停") { session.togglePause() }
                    Button("停止并保存") { session.stop() }.buttonStyle(.borderedProminent)
                } else {
                    if let file = session.savedFile { Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) } }
                    Button("开始录音…") { session.start() }.buttonStyle(.borderedProminent).tint(.red).disabled(session.phase != .ready)
                }
            }.controlSize(.large)
        }.padding(20).frame(width: 420, height: 296)
    }
}
