import AppKit

/// All annotation geometry is in image points, with the origin at the top left.
/// Pixel conversion happens only at export, independently on each axis.
enum AnnotationTool: String, CaseIterable {
    case select, rectangle, ellipse, line, arrow, pen, text, number, mosaic, redact, highlight, spotlight, magnifier

    var title: String {
        switch self {
        case .line: return "直线"
        case .highlight: return "高亮"
        case .spotlight: return "聚光灯"
        case .magnifier: return "放大镜"
        case .select: return "选择"
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .pen: return "画笔"
        case .text: return "文字"
        case .number: return "序号"
        case .mosaic: return "马赛克"
        case .redact: return "遮挡"
        }
    }
}

struct AnnotationStyle {
    var color: NSColor = .systemRed
    var opacity: CGFloat = 1
    var doubleArrow = false
    var dashed = false
    var softMosaic = false
    var lineWidth: CGFloat = 3
    var fontSize: CGFloat = 24
    /// In image points, so Retina exports use correspondingly larger pixel blocks.
    var mosaicBlockSize: CGFloat = 12
}

struct Annotation {
    let id: UUID
    var tool: AnnotationTool
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint]
    var text: String
    var number: Int
    var style: AnnotationStyle

    init(id: UUID = UUID(), tool: AnnotationTool, start: CGPoint, end: CGPoint? = nil,
         points: [CGPoint] = [], text: String = "", number: Int = 1,
         style: AnnotationStyle = AnnotationStyle()) {
        self.id = id
        self.tool = tool
        self.start = start
        self.end = end ?? start
        self.points = points
        self.text = text
        self.number = number
        self.style = style
    }

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var bounds: CGRect {
        switch tool {
        case .text:
            let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: style.fontSize, weight: .semibold)]
            let size = (text as NSString).size(withAttributes: attributes)
            return CGRect(origin: start, size: CGSize(width: max(1, ceil(size.width)), height: max(style.fontSize * 1.3, ceil(size.height))))
        case .number:
            let radius = max(14, style.fontSize * 0.7)
            return CGRect(x: start.x - radius, y: start.y - radius, width: radius * 2, height: radius * 2)
        case .pen:
            guard let first = points.first else { return CGRect(origin: start, size: .zero) }
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min() ?? first.x, y: ys.min() ?? first.y,
                          width: (xs.max() ?? first.x) - (xs.min() ?? first.x),
                          height: (ys.max() ?? first.y) - (ys.min() ?? first.y))
        default: return rect
        }
    }

    func translated(by delta: CGSize) -> Annotation {
        var copy = self
        copy.start.x += delta.width
        copy.start.y += delta.height
        copy.end.x += delta.width
        copy.end.y += delta.height
        copy.points = points.map { CGPoint(x: $0.x + delta.width, y: $0.y + delta.height) }
        return copy
    }

    func hitTest(_ point: CGPoint, tolerance: CGFloat = 6) -> Bool {
        let padding = max(tolerance, style.lineWidth / 2)
        switch tool {
        case .line, .arrow:
            return Self.distance(point, to: start, end) <= max(padding, style.lineWidth * 2)
        case .pen:
            if points.count == 1 { return hypot(point.x - points[0].x, point.y - points[0].y) <= padding }
            return zip(points, points.dropFirst()).contains { Self.distance(point, to: $0.0, $0.1) <= padding }
        case .ellipse:
            let box = rect.insetBy(dx: -padding, dy: -padding)
            guard box.width > 0, box.height > 0 else { return false }
            let x = (point.x - box.midX) / (box.width / 2), y = (point.y - box.midY) / (box.height / 2)
            return x * x + y * y <= 1
        default: return bounds.insetBy(dx: -padding, dy: -padding).contains(point)
        }
    }

    private static func distance(_ p: CGPoint, to a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let length = dx * dx + dy * dy
        guard length > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        return hypot(p.x - a.x - t * dx, p.y - a.y - t * dy)
    }
}

@MainActor
final class AnnotationDocument {
    let source: CGImage
    /// Immutable cached raster used exclusively by interactive preview rendering.
    let previewSource: CGImage
    let imageSize: CGSize
    private(set) var annotations: [Annotation] = []
    private var undoStates: [[Annotation]] = []
    private var redoStates: [[Annotation]] = []
    var onChange: (() -> Void)?

    init(image: NSImage) throws {
        // NSImage(cgImage:size:) may contain a snapshot representation whose advertised
        // pixelsWide reflects the screen scale, not the underlying CGImage dimensions.
        // Resolve each representation separately before choosing the native raster.
        let largestBitmap = image.representations.compactMap { representation -> CGImage? in
            if let bitmap = representation as? NSBitmapImageRep { return bitmap.cgImage }
            let singleRepresentation = NSImage(size: image.size)
            singleRepresentation.addRepresentation(representation)
            return singleRepresentation.bitmapCGImage
        }.max { Double($0.width) * Double($0.height) < Double($1.width) * Double($1.height) }
        guard let source = largestBitmap ?? image.bitmapCGImage else { throw AnnotationRenderError.invalidImage }
        self.source = source
        previewSource = try AnnotationRenderer.makePreviewSource(from: source)
        let size = image.size
        imageSize = CGSize(width: size.width.isFinite && size.width > 0 ? size.width : CGFloat(source.width),
                           height: size.height.isFinite && size.height > 0 ? size.height : CGFloat(source.height))
    }

    /// Re-cropping changes the top-left origin. Keep edits attached to the same screen pixels,
    /// including edits that are currently undone or temporarily outside the crop.
    func recropped(to image: NSImage, from old: CGRect, to new: CGRect) throws -> AnnotationDocument {
        let result = try AnnotationDocument(image: image)
        let delta = CGSize(width: old.minX - new.minX, height: new.maxY - old.maxY)
        func shifted(_ state: [Annotation]) -> [Annotation] { state.map { $0.translated(by: delta) } }
        result.annotations = shifted(annotations)
        result.undoStates = undoStates.map(shifted)
        result.redoStates = redoStates.map(shifted)
        return result
    }

    var canUndo: Bool { !undoStates.isEmpty }
    var canRedo: Bool { !redoStates.isEmpty }
    var nextNumber: Int { (annotations.filter { $0.tool == .number }.map(\.number).max() ?? 0) + 1 }

    func add(_ annotation: Annotation) { commit(annotations + [annotation]) }
    func replace(_ annotation: Annotation) {
        guard let index = annotations.firstIndex(where: { $0.id == annotation.id }) else { return }
        var updated = annotations
        updated[index] = annotation
        commit(updated)
    }
    func remove(id: UUID) {
        guard annotations.contains(where: { $0.id == id }) else { return }
        commit(annotations.filter { $0.id != id })
    }
    func undo() {
        guard let previous = undoStates.popLast() else { return }
        redoStates.append(annotations)
        annotations = previous
        onChange?()
    }
    func redo() {
        guard let next = redoStates.popLast() else { return }
        undoStates.append(annotations)
        annotations = next
        onChange?()
    }
    func annotation(at point: CGPoint, tolerance: CGFloat = 6) -> Annotation? {
        annotations.reversed().first { $0.hitTest(point, tolerance: tolerance) }
    }
    /// Preserve the logical image coordinates even when preview pixels are downsampled.
    func previewImage(annotations override: [Annotation]? = nil) throws -> NSImage {
        let bitmap = try AnnotationRenderer.render(source: previewSource, imageSize: imageSize, annotations: override ?? annotations)
        return NSImage(cgImage: bitmap, size: imageSize)
    }
    /// Export always starts from the native source, never from the preview cache.
    func renderedImage(annotations override: [Annotation]? = nil) throws -> NSImage {
        let bitmap = try AnnotationRenderer.render(source: source, imageSize: imageSize, annotations: override ?? annotations)
        return NSImage(cgImage: bitmap, size: imageSize)
    }
    private func commit(_ updated: [Annotation]) {
        undoStates.append(annotations)
        // Bound snapshot history, especially for long brush strokes.
        if undoStates.count > 100 { undoStates.removeFirst() }
        annotations = updated
        redoStates.removeAll()
        onChange?()
    }
}
