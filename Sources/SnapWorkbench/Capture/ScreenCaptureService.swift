import AppKit
import ScreenCaptureKit

@MainActor
enum ScreenCaptureService {
    static func requirePermission() throws {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw AppError.message("请在系统设置 → 隐私与安全性 → 屏幕与系统音频录制中允许 SnapWorkbench，然后重新打开应用。")
        }
    }
    static func content() async throws -> SCShareableContent {
        try requirePermission()
        return try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
    }
    static func capture(region: CGRect? = nil) async throws -> NSImage {
        let screen = region.flatMap { rect in NSScreen.screens.max(by: { area($0.frame.intersection(rect)) < area($1.frame.intersection(rect)) }) } ?? NSScreen.underMouse
        let rect = (region ?? screen.frame).intersection(screen.frame)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { throw AppError.message("截图区域为空。") }
        let available = try await content()
        guard let display = available.displays.first(where: { $0.displayID == screen.displayID }) else { throw AppError.message("找不到目标显示器，请重新选择截图区域。") }
        let ownApps = available.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
        let config = SCStreamConfiguration()
        config.sourceRect = CaptureGeometry.sourceRect(region: rect, screen: screen.frame)
        config.width = max(1, Int((rect.width * screen.backingScaleFactor).rounded()))
        config.height = max(1, Int((rect.height * screen.backingScaleFactor).rounded()))
        config.showsCursor = UserDefaults.standard.bool(forKey: "captureCursor")
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return NSImage(cgImage: image, size: rect.size)
    }
    static func windows() async throws -> [SCWindow] {
        let available = try await content()
        return available.windows.filter { $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier && $0.frame.width > 40 && $0.frame.height > 40 && $0.windowLayer == 0 }
    }
    static func capture(window: SCWindow) async throws -> NSImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = max(1, Int(filter.contentRect.width * scale))
        config.height = max(1, Int(filter.contentRect.height * scale))
        config.showsCursor = UserDefaults.standard.bool(forKey: "captureCursor")
        config.ignoreShadowsSingleWindow = true
        let cg = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return NSImage(cgImage: cg, size: window.frame.size)
    }
    private static func area(_ rect: CGRect) -> CGFloat { rect.isNull ? 0 : rect.width * rect.height }
}
