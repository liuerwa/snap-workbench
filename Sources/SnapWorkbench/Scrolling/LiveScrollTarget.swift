import CoreGraphics

/// Bind automatic scrolling to one window. A toolbar click targets the page,
/// not the button under the pointer. Never move the user's physical cursor.
struct LiveScrollTarget {
    private let window: Int
    private var toolbarAnchor: CGPoint?
    private var sent = false
    private var unchanged = 0
    private var hasMoved = false

    init?(mouse: CGPoint, region: CGRect, bar: CGRect, windowAt: (CGPoint) -> Int?) {
        let point: CGPoint
        if bar.contains(mouse) {
            let candidates = [CGPoint(x: region.midX, y: region.midY),
                              CGPoint(x: region.midX, y: region.maxY - region.height * 0.25),
                              CGPoint(x: region.midX, y: region.minY + region.height * 0.25)]
            guard let anchor = candidates.first(where: { region.contains($0) && !bar.contains($0) }) else { return nil }
            toolbarAnchor = anchor
            point = anchor
        } else {
            guard region.contains(mouse) else { return nil }
            point = mouse
        }
        guard let id = windowAt(point) else { return nil }
        window = id
    }

    enum Step: Equatable {
        case scroll(CGPoint), leftRegion, changedWindow, noMovement, reachedEnd
    }

    mutating func step(mouse: CGPoint, region: CGRect, bar: CGRect, duplicate: Bool,
                       windowAt: (CGPoint) -> Int?) -> Step {
        let point: CGPoint
        if let anchor = toolbarAnchor, bar.contains(mouse), !bar.contains(anchor) {
            point = anchor
        } else {
            guard region.contains(mouse), !bar.contains(mouse) else { return .leftRegion }
            toolbarAnchor = nil
            point = mouse
        }
        guard windowAt(point) == window else { return .changedWindow }
        if sent {
            if !duplicate { hasMoved = true }
            unchanged = duplicate ? unchanged + 1 : 0
            if unchanged >= 2 { return hasMoved ? .reachedEnd : .noMovement }
        }
        sent = true
        return .scroll(point)
    }
}

/// Wheel input is expressed in points, but applications may accelerate it.
/// Compare stitched pixels to viewport pixels so this works at any display scale.
struct LiveScrollPace {
    private var fraction = 0.16
    private var recovering = false

    mutating func pauseForRetry() {
        guard !recovering else { return }
        fraction = max(0.04, fraction / 2)
        recovering = true
    }

    mutating func nextStep(points: CGFloat, viewportPixels: Int, advanced: Int) -> Int32 {
        if !recovering && advanced > 0 && viewportPixels > 0 {
            let progress = Double(advanced) / Double(viewportPixels)
            if progress > 0.24 {
                fraction = max(0.04, fraction * 0.16 / progress)
            } else if progress < 0.14 {
                fraction = min(0.20, fraction + 0.01)
            }
        }
        recovering = false
        return Int32(max(1, min(300, (points * fraction).rounded())))
    }
}
