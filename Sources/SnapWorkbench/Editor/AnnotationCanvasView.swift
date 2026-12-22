import AppKit

@MainActor
final class AnnotationCanvasView: NSView {
    let document: AnnotationDocument
    var tool: AnnotationTool = .select {
        didSet { cancelGesture(); needsDisplay = true; window?.invalidateCursorRects(for: self) }
    }
    var style = AnnotationStyle()
    private(set) var selectedID: UUID?
    private(set) var zoom: CGFloat = 1
    var onTextRequest: ((CGPoint, Annotation?) -> Void)?
    var onSelectionChange: ((Annotation?) -> Void)?
    var onExport: ((ImageAction) -> Void)?
    var onZoomRequest: ((CGFloat?) -> Void)?
    var onEscape: (() -> Void)?
    var onStyleChange: ((AnnotationStyle) -> Void)?
    var onError: ((Error) -> Void)?
    private var rendered: NSImage?
    private var draft: Annotation?
    var hasDraft: Bool { draft != nil }
    private var moving: Annotation?
    private var dragOrigin: CGPoint?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    init(document: AnnotationDocument) {
        self.document = document
        super.init(frame: CGRect(origin: .zero, size: document.imageSize))
        refresh()
        setAccessibilityLabel("标注画布")
        setAccessibilityHelp("拖动绘制；选择工具可拖动已有标注。Delete 删除，Escape 取消。")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var imageRect: CGRect {
        let size = CGSize(width: document.imageSize.width * zoom, height: document.imageSize.height * zoom)
        return CGRect(x: max(0, (bounds.width - size.width) / 2),
                      y: max(0, (bounds.height - size.height) / 2), width: size.width, height: size.height)
    }

    func layoutCanvas(viewport: CGSize, zoom newZoom: CGFloat) {
        zoom = max(0.001, min(16, newZoom))
        setFrameSize(CGSize(width: max(viewport.width, document.imageSize.width * zoom),
                            height: max(viewport.height, document.imageSize.height * zoom)))
        needsDisplay = true
    }

    func imagePoint(from viewPoint: CGPoint, clamped: Bool = false) -> CGPoint {
        let point = CGPoint(x: (viewPoint.x - imageRect.minX) / zoom, y: (viewPoint.y - imageRect.minY) / zoom)
        guard clamped else { return point }
        return CGPoint(x: max(0, min(document.imageSize.width, point.x)),
                       y: max(0, min(document.imageSize.height, point.y)))
    }

    func viewPoint(from imagePoint: CGPoint) -> CGPoint {
        CGPoint(x: imageRect.minX + imagePoint.x * zoom, y: imageRect.minY + imagePoint.y * zoom)
    }

    func refresh() {
        draft = nil
        moving = nil
        dragOrigin = nil
        if let id = selectedID, !document.annotations.contains(where: { $0.id == id }) { selectedID = nil }
        rebuildPreview()
    }

    func clearSelection() {
        selectedID = nil
        needsDisplay = true
    }

    func updateSelectedStyle(_ update: (inout AnnotationStyle) -> Void) {
        update(&style)
        guard let id = selectedID, var annotation = document.annotations.first(where: { $0.id == id }) else { return }
        update(&annotation.style)
        document.replace(annotation)
    }

    private func rebuildPreview() {
        var annotations = document.annotations
        if let draft {
            if let index = annotations.firstIndex(where: { $0.id == draft.id }) { annotations[index] = draft }
            else { annotations.append(draft) }
        }
        do { rendered = try document.previewImage(annotations: annotations) }
        catch { onError?(error) }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(calibratedWhite: 0.15, alpha: 1).setFill()
        bounds.fill()
        let imageBounds = imageRect
        // A checkerboard makes transparent screenshot regions visible without altering export.
        NSColor.white.setFill()
        imageBounds.fill()
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.clip(to: imageBounds)
            NSColor(calibratedWhite: 0.88, alpha: 1).setFill()
            let tile: CGFloat = 12
            let visible = imageBounds.intersection(dirtyRect)
            if !visible.isEmpty {
                let firstX = Int(floor((visible.minX - imageBounds.minX) / tile))
                let lastX = Int(ceil((visible.maxX - imageBounds.minX) / tile))
                let firstY = Int(floor((visible.minY - imageBounds.minY) / tile))
                let lastY = Int(ceil((visible.maxY - imageBounds.minY) / tile))
                for y in firstY...lastY {
                    for x in firstX...lastX where (x + y) % 2 == 0 {
                        CGRect(x: imageBounds.minX + CGFloat(x) * tile, y: imageBounds.minY + CGFloat(y) * tile,
                               width: tile, height: tile).fill()
                    }
                }
            }
            context.restoreGState()
        }
        rendered?.draw(in: imageBounds, from: .zero, operation: .sourceOver, fraction: 1,
                       respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        if let id = selectedID,
           let selected = draft?.id == id ? draft : document.annotations.first(where: { $0.id == id }) {
            let box = selected.bounds.insetBy(dx: -4 / zoom, dy: -4 / zoom)
            let origin = viewPoint(from: box.origin)
            let display = CGRect(origin: origin, size: CGSize(width: max(6, box.width * zoom), height: max(6, box.height * zoom)))
            NSColor.white.setStroke()
            let outline = NSBezierPath(rect: display)
            outline.lineWidth = 3
            outline.stroke()
            NSColor.controlAccentColor.setStroke()
            outline.lineWidth = 1
            outline.setLineDash([5, 3], count: 2, phase: 0)
            outline.stroke()
        }
    }

    override func resetCursorRects() {
        addCursorRect(imageRect, cursor: tool == .select ? .arrow : (tool == .text ? .iBeam : .crosshair))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let location = convert(event.locationInWindow, from: nil)
        guard imageRect.contains(location) else { selectedID = nil; needsDisplay = true; return }
        let point = imagePoint(from: location, clamped: true)
        switch tool {
        case .select:
            let selected = document.annotation(at: point, tolerance: 6 / zoom)
            selectedID = selected?.id
            if let selected { style = selected.style }
            onSelectionChange?(selected)
            if event.clickCount == 2, let selected, selected.tool == .text {
                onTextRequest?(selected.start, selected)
            } else {
                moving = selected
                dragOrigin = point
            }
            needsDisplay = true
        case .text:
            selectedID = nil
            onTextRequest?(point, nil)
        case .number:
            let annotation = Annotation(tool: .number, start: point, number: document.nextNumber, style: style)
            selectedID = annotation.id
            document.add(annotation)
        default:
            selectedID = nil
            dragOrigin = point
            draft = Annotation(tool: tool, start: point, points: tool == .pen ? [point] : [], style: style)
            rebuildPreview()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin else { return }
        let point = imagePoint(from: convert(event.locationInWindow, from: nil), clamped: true)
        if let moving {
            // Keep at least part of a moved annotation on the image.
            let box = moving.bounds
            let dx = max(-box.maxX + 1, min(document.imageSize.width - box.minX - 1, point.x - origin.x))
            let dy = max(-box.maxY + 1, min(document.imageSize.height - box.minY - 1, point.y - origin.y))
            draft = moving.translated(by: CGSize(width: dx, height: dy))
        } else if var current = draft {
            current.end = point
            if event.modifierFlags.contains(.shift), [.line, .arrow].contains(current.tool) {
                if abs(point.x - origin.x) > abs(point.y - origin.y) { current.end.y = origin.y }
                else { current.end.x = origin.x }
            }
            if current.tool == .pen {
                let last = current.points.last ?? origin
                if hypot(point.x - last.x, point.y - last.y) >= 0.5 / zoom { current.points.append(point) }
            }
            draft = current
        }
        rebuildPreview()
        autoscroll(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        guard let current = draft else { moving = nil; dragOrigin = nil; return }
        let wasMoving = moving != nil
        draft = nil
        moving = nil
        dragOrigin = nil
        if wasMoving {
            if let original = document.annotations.first(where: { $0.id == current.id }),
               original.start != current.start { document.replace(current) }
            else { rebuildPreview() }
        } else {
            let minimum = 2 / zoom
            let valid: Bool
            switch current.tool {
            case .rectangle, .ellipse, .mosaic, .redact, .highlight, .spotlight, .magnifier:
                valid = current.rect.width >= minimum && current.rect.height >= minimum
            case .pen: valid = true
            default: valid = hypot(current.end.x - current.start.x, current.end.y - current.start.y) >= minimum
            }
            if valid {
                selectedID = current.id
                document.add(current)
            } else { rebuildPreview() }
        }
    }

    func cancelGesture() {
        draft = nil
        moving = nil
        dragOrigin = nil
        rebuildPreview()
    }

    override func cancelOperation(_ sender: Any?) {
        if draft != nil || moving != nil { cancelGesture() }
        else if selectedID != nil { selectedID = nil; needsDisplay = true }
        else { onEscape?() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder is NSTextView { return super.performKeyEquivalent(with: event) }
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers.contains(.command), !modifiers.contains(.control), !modifiers.contains(.option) else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "z":
            cancelGesture()
            if modifiers.contains(.shift) { document.redo() } else { document.undo() }
        case "c": onExport?(.copy)
        case "s": onExport?(.save)
        case "0": onZoomRequest?(nil)
        case "+", "=": onZoomRequest?(zoom * 1.25)
        case "-": onZoomRequest?(zoom / 1.25)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        if performKeyEquivalent(with: event) { return }
        switch event.keyCode {
        case 51, 117:
            cancelGesture()
            if let selectedID { document.remove(id: selectedID) }
        case 53: cancelOperation(nil)
        default: super.keyDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let selectedID, let mark = document.annotations.first(where: { $0.id == selectedID }),
              event.scrollingDeltaY != 0, event.momentumPhase.isEmpty else { super.scrollWheel(with: event); return }
        let point = imagePoint(from: convert(event.locationInWindow, from: nil))
        let alpha = mark.hitTest(point) && mark.tool != .redact && mark.tool != .mosaic
        let delta = max(-2, min(2, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.1 : 1)))
        updateSelectedStyle { style in
            if alpha { style.opacity = min(1, max(0.05, style.opacity + delta * 0.05)) }
            else if mark.tool == .text || mark.tool == .number { style.fontSize = min(120, max(8, style.fontSize + delta)) }
            else if mark.tool == .mosaic { style.mosaicBlockSize = min(60, max(3, style.mosaicBlockSize + delta)) }
            else { style.lineWidth = min(40, max(0.5, style.lineWidth + delta)) }
        }
        onStyleChange?(style)
    }

    override func magnify(with event: NSEvent) { onZoomRequest?(zoom * (1 + event.magnification)) }
}
