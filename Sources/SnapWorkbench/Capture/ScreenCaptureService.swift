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
    static func capture(region: CGRect? = nil, includeCursor: Bool? = nil) async throws -> NSImage {
        let screen = region.flatMap { rect in NSScreen.screens.max(by: { area($0.frame.intersection(rect)) < area($1.frame.intersection(rect)) }) } ?? NSScreen.underMouse
        let rect = (region ?? screen.frame).intersection(screen.frame)
        guard !rect.isNull, rect.width >= 1, rect.height >= 1 else { throw AppError.message("截图区域为空。") }
        let filter = try await displayFilter(for: screen)
        return try await snapshot(rect, screen: screen, filter: filter, includeCursor: includeCursor)
    }

    /// Reuse only the display filter within one scrolling session. Avoid listing
    /// every window between frames, but always capture fresh pixels without a cursor.
    static func liveCapture() -> @MainActor (CGRect) async throws -> NSImage {
        var cached: (id: CGDirectDisplayID, frame: CGRect, scale: CGFloat, filter: SCContentFilter)?
        return { region in
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(region) }) else {
                throw AppError.message("显示器已变化，请重新框选。")
            }
            do {
                let filter: SCContentFilter
                if let cached, cached.id == screen.displayID, cached.frame == screen.frame,
                   cached.scale == screen.backingScaleFactor {
                    try requirePermission()
                    filter = cached.filter
                } else {
                    filter = try await displayFilter(for: screen)
                    cached = (screen.displayID, screen.frame, screen.backingScaleFactor, filter)
                }
                return try await snapshot(region, screen: screen, filter: filter, includeCursor: false)
            } catch {
                cached = nil
                throw error
            }
        }
    }

    private static func displayFilter(for screen: NSScreen) async throws -> SCContentFilter {
        let available = try await content()
        guard let display = available.displays.first(where: { $0.displayID == screen.displayID }) else { throw AppError.message("找不到目标显示器，请重新选择截图区域。") }
        let ownApps = available.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        return SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: [])
    }

    private static func snapshot(_ rect: CGRect, screen: NSScreen, filter: SCContentFilter,
                                 includeCursor: Bool?) async throws -> NSImage {
        let config = SCStreamConfiguration()
        config.sourceRect = CaptureGeometry.sourceRect(region: rect, screen: screen.frame)
        config.width = max(1, Int((rect.width * screen.backingScaleFactor).rounded()))
        config.height = max(1, Int((rect.height * screen.backingScaleFactor).rounded()))
        config.showsCursor = includeCursor ?? UserDefaults.standard.bool(forKey: "captureCursor")
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return NSImage(cgImage: image, size: rect.size)
    }
    /// Core Graphics returns front-to-back order; skip menu extras, desktop and our own windows.
    static func visibleWindows() -> [(id: CGWindowID, frame: CGRect)] {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  row[kCGWindowOwnerPID as String] as? Int32 != ProcessInfo.processInfo.processIdentifier,
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let info = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: info), frame.width > 40, frame.height > 40 else { return nil }
            guard let id = row[kCGWindowNumber as String] as? CGWindowID else { return nil }
            return (id, frame)
        }
    }
    static func capture(ids: [CGWindowID], screen: NSScreen, region: CGRect) async throws -> NSImage {
        let content = try await content()
        let chosen = content.windows.filter { ids.contains($0.windowID) && $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier }
        guard !ids.isEmpty, chosen.count == ids.count, let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
            throw AppError.message("所选窗口已关闭或屏幕发生变化，请重新选择。")
        }
        let filter = SCContentFilter(display: display, including: chosen)
        let config = SCStreamConfiguration()
        config.backgroundColor = CGColor.clear
        config.ignoreShadowsDisplay = true
        config.showsCursor = UserDefaults.standard.bool(forKey: "captureCursor")
        config.sourceRect = CaptureGeometry.sourceRect(region: region, screen: screen.frame)
        config.width = Int((region.width * screen.backingScaleFactor).rounded())
        config.height = Int((region.height * screen.backingScaleFactor).rounded())
        let bitmap = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return NSImage(cgImage: bitmap, size: region.size)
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
