import AppKit
import Combine
import Sparkle

/// Uses Sparkle's signed download/installation flow. No GitHub credentials are shipped in the app.
@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate, NSMenuItemValidation {
    static let shared = AppUpdates()
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = true
    @Published private(set) var statusMessage = ""
    private var controller: SPUStandardUpdaterController!
    private var observations = Set<AnyCancellable>()
    private var started = false
    private var postponedInstallation: Task<Void, Never>?

    static var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发版"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(version) (\(build))"
    }
    static let downloadsURL = URL(string: "https://github.com/liuerwa/snap-workbench/releases/latest")!

    private override init() {
        super.init()
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.canCheckForUpdates = value }.store(in: &observations)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in self?.automaticallyChecksForUpdates = value }.store(in: &observations)
    }
    var isStarted: Bool { started }

    func start() {
        guard !started else { return }
        do {
            try controller.updater.start()
            started = true
            automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
        } catch { statusMessage = "更新服务未启动：\(error.localizedDescription)" }
    }
    @objc func checkForUpdates(_ sender: Any? = nil) {
        guard canCheckForUpdates else { return }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(sender)
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { canCheckForUpdates }
    func setAutomaticChecks(_ enabled: Bool) { controller.updater.automaticallyChecksForUpdates = enabled }
    func openDownloads() { NSWorkspace.shared.open(Self.downloadsURL) }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        statusMessage = "检查更新未完成：\(error.localizedDescription)"
    }
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        statusMessage = "发现新版本 \(item.displayVersionString)。"
    }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        statusMessage = "当前已是可用的最新版本。"
    }
    private var mediaBusy: Bool { RecordingWindowController.hasBusyOperations || AudioMemoController.shared.isBusy }
    // An update must not interrupt a recording or a video export. Sparkle retries once the work ends.
    func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                 untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        guard mediaBusy else { return false }
        statusMessage = "更新已就绪，等待录音、录屏或视频导出完成后安装。"
        postponedInstallation?.cancel()
        postponedInstallation = Task { @MainActor in
            while mediaBusy {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            installHandler()
        }
        return true
    }
}
