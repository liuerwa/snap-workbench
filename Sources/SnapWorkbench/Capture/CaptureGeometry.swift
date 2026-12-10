import AppKit

/// AppKit screen coordinates use the bottom left; ScreenCaptureKit source rectangles use top left.
enum CaptureGeometry {
    static func sourceRect(region: CGRect, screen: CGRect) -> CGRect {
        let clipped = region.intersection(screen)
        guard !clipped.isNull else { return .zero }
        return CGRect(x: clipped.minX - screen.minX, y: screen.maxY - clipped.maxY,
                      width: clipped.width, height: clipped.height)
    }
    static func pixelRect(region: CGRect, screen: CGRect, pixelSize: CGSize) -> CGRect {
        let source = sourceRect(region: region, screen: screen)
        return CGRect(x: source.minX * pixelSize.width / screen.width,
                      y: source.minY * pixelSize.height / screen.height,
                      width: source.width * pixelSize.width / screen.width,
                      height: source.height * pixelSize.height / screen.height).integral
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID() }
    static var underMouse: NSScreen { screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? main ?? screens[0] }
}
