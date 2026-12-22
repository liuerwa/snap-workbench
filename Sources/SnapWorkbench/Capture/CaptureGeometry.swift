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

/// All coordinates below are relative to one unflipped display overlay.
enum SelectionHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left, move

    func center(in r: CGRect) -> CGPoint {
        switch self {
        case .topLeft: return .init(x: r.minX, y: r.maxY)
        case .top: return .init(x: r.midX, y: r.maxY)
        case .topRight: return .init(x: r.maxX, y: r.maxY)
        case .right: return .init(x: r.maxX, y: r.midY)
        case .bottomRight: return .init(x: r.maxX, y: r.minY)
        case .bottom: return .init(x: r.midX, y: r.minY)
        case .bottomLeft: return .init(x: r.minX, y: r.minY)
        case .left: return .init(x: r.minX, y: r.midY)
        case .move: return .init(x: r.midX, y: r.midY)
        }
    }

    func adjust(_ r: CGRect, dx: CGFloat, dy: CGFloat, in bounds: CGRect) -> CGRect {
        var x = r.minX, y = r.minY, right = r.maxX, top = r.maxY
        if self == .move {
            return r.offsetBy(dx: min(bounds.maxX - right, max(bounds.minX - x, dx)),
                              dy: min(bounds.maxY - top, max(bounds.minY - y, dy)))
        }
        if [.left, .topLeft, .bottomLeft].contains(self) { x = min(right - 2, max(bounds.minX, x + dx)) }
        if [.right, .topRight, .bottomRight].contains(self) { right = max(x + 2, min(bounds.maxX, right + dx)) }
        if [.bottom, .bottomLeft, .bottomRight].contains(self) { y = min(top - 2, max(bounds.minY, y + dy)) }
        if [.top, .topLeft, .topRight].contains(self) { top = max(y + 2, min(bounds.maxY, top + dy)) }
        return CGRect(x: x, y: y, width: right - x, height: top - y)
    }
}

extension CaptureGeometry {
    static func toolbarFrame(selection: CGRect, size: CGSize, bounds: CGRect) -> CGRect {
        let below = selection.minY - size.height - 10
        let above = selection.maxY + 10
        let y = below >= bounds.minY ? below : (above + size.height <= bounds.maxY ? above : bounds.minY)
        return CGRect(x: max(bounds.minX, min(bounds.maxX - size.width, selection.maxX - size.width)),
                      y: y, width: size.width, height: size.height)
    }

    static func localWindows(_ frames: [CGRect], screen: CGRect, primaryTop: CGFloat) -> [CGRect] {
        frames.compactMap { frame in
            let global = CGRect(x: frame.minX, y: primaryTop - frame.maxY, width: frame.width, height: frame.height)
            let clipped = global.intersection(screen)
            guard clipped.width >= 2, clipped.height >= 2 else { return nil }
            return clipped.offsetBy(dx: -screen.minX, dy: -screen.minY)
        }
    }
}
