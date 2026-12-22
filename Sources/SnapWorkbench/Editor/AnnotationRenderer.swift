import AppKit
import CoreText

enum AnnotationRenderError: LocalizedError {
    case invalidImage, allocationFailed
    var errorDescription: String? {
        switch self {
        case .invalidImage: return "无法读取图片，请重新截图。"
        case .allocationFailed: return "图片过大或内存不足，无法生成标注图片。"
        }
    }
}

@MainActor
enum AnnotationRenderer {
    /// Downsample once per document. A square image also respects the 4 MP cap.
    /// Small images retain their original raster without an extra allocation.
    static func makePreviewSource(from source: CGImage) throws -> CGImage {
        let width = CGFloat(source.width), height = CGFloat(source.height)
        let scale = min(1, min(2400 / max(width, height), sqrt(4_000_000 / (width * height))))
        guard scale < 1 else { return source }
        let previewWidth = max(1, Int((width * scale).rounded(.down)))
        let previewHeight = max(1, Int((height * scale).rounded(.down)))
        guard let context = bitmap(width: previewWidth, height: previewHeight) else {
            throw AnnotationRenderError.allocationFailed
        }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: previewWidth, height: previewHeight))
        guard let result = context.makeImage() else { throw AnnotationRenderError.allocationFailed }
        return result
    }

    static func render(source: CGImage, imageSize: CGSize, annotations: [Annotation]) throws -> CGImage {
        guard imageSize.width.isFinite, imageSize.height.isFinite, imageSize.width > 0, imageSize.height > 0 else {
            throw AnnotationRenderError.invalidImage
        }
        guard let context = bitmap(width: source.width, height: source.height) else {
            throw AnnotationRenderError.allocationFailed
        }
        let scaleX = CGFloat(source.width) / imageSize.width
        let scaleY = CGFloat(source.height) / imageSize.height
        context.scaleBy(x: scaleX, y: scaleY)
        context.translateBy(x: 0, y: imageSize.height)
        context.scaleBy(x: 1, y: -1)
        let imageRect = CGRect(origin: .zero, size: imageSize)
        drawImage(source, in: imageRect, context: context)
        for annotation in annotations {
            context.saveGState()
            context.clip(to: imageRect)
            if annotation.tool != .redact && annotation.tool != .mosaic {
                context.setAlpha(max(0.05, min(1, annotation.style.opacity)))
            }
            if annotation.tool == .magnifier {
                try magnify(annotation, context: context, imageSize: imageSize, scaleX: scaleX, scaleY: scaleY)
            } else if annotation.tool == .mosaic {
                try drawMosaic(annotation, context: context, imageSize: imageSize,
                               scaleX: scaleX, scaleY: scaleY)
            } else if annotation.tool == .redact {
                let pixels = pixelRect(for: annotation.rect, imageSize: imageSize,
                                       pixelWidth: source.width, pixelHeight: source.height)
                if !pixels.isNull, !pixels.isEmpty {
                    var snapped = annotation
                    snapped.start = CGPoint(x: pixels.minX / scaleX, y: pixels.minY / scaleY)
                    snapped.end = CGPoint(x: pixels.maxX / scaleX, y: pixels.maxY / scaleY)
                    draw(snapped, context: context)
                }
            } else {
                draw(annotation, context: context)
            }
            context.restoreGState()
        }
        guard let result = context.makeImage() else { throw AnnotationRenderError.allocationFailed }
        return result
    }

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// CGImage scanlines are top first; compensate for our top-left drawing transform.
    private static func drawImage(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    static func pixelRect(for rect: CGRect, imageSize: CGSize, pixelWidth: Int, pixelHeight: Int) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .null }
        let clipped = rect.standardized.intersection(CGRect(origin: .zero, size: imageSize))
        guard !clipped.isNull, !clipped.isEmpty else { return .null }
        let sx = CGFloat(pixelWidth) / imageSize.width, sy = CGFloat(pixelHeight) / imageSize.height
        return CGRect(x: clipped.minX * sx, y: clipped.minY * sy,
                      width: clipped.width * sx, height: clipped.height * sy).integral
            .intersection(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
    }

    private static func drawMosaic(_ a: Annotation, context: CGContext, imageSize: CGSize,
                                   scaleX: CGFloat, scaleY: CGFloat) throws {
        guard let snapshot = context.makeImage() else { throw AnnotationRenderError.allocationFailed }
        let pixels = pixelRect(for: a.rect, imageSize: imageSize, pixelWidth: snapshot.width, pixelHeight: snapshot.height)
        guard !pixels.isNull, !pixels.isEmpty, let crop = snapshot.cropping(to: pixels) else { return }
        let block = max(2, a.style.mosaicBlockSize)
        let width = max(1, Int(ceil(pixels.width / (block * scaleX))))
        let height = max(1, Int(ceil(pixels.height / (block * scaleY))))
        guard let small = bitmap(width: width, height: height) else { throw AnnotationRenderError.allocationFailed }
        small.interpolationQuality = .high
        small.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let mosaic = small.makeImage() else { throw AnnotationRenderError.allocationFailed }
        context.interpolationQuality = a.style.softMosaic ? .high : .none
        // Cover the full integral pixel region, including fractional logical edges.
        let target = CGRect(x: pixels.minX / scaleX, y: pixels.minY / scaleY,
                            width: pixels.width / scaleX, height: pixels.height / scaleY)
        context.setBlendMode(.copy)
        drawImage(mosaic, in: target, context: context)
    }

    // Read only the composite so a lens placed over a redaction cannot reveal its source.
    private static func magnify(_ a: Annotation, context: CGContext, imageSize: CGSize, scaleX: CGFloat, scaleY: CGFloat) throws {
        guard !a.rect.isEmpty, let snapshot = context.makeImage() else { return }
        let sample = a.rect.insetBy(dx: a.rect.width / 4, dy: a.rect.height / 4)
        let pixels = pixelRect(for: sample, imageSize: imageSize, pixelWidth: snapshot.width, pixelHeight: snapshot.height)
        guard !pixels.isEmpty, let crop = snapshot.cropping(to: pixels) else { return }
        let box = CGRect(x: a.rect.midX + (pixels.minX / scaleX - a.rect.midX) * 2,
                         y: a.rect.midY + (pixels.minY / scaleY - a.rect.midY) * 2,
                         width: pixels.width / scaleX * 2, height: pixels.height / scaleY * 2)
        context.saveGState(); context.addEllipse(in: a.rect); context.clip()
        drawImage(crop, in: box, context: context); context.restoreGState()
        context.setStrokeColor(a.style.color.cgColor); context.setLineWidth(a.style.lineWidth); context.strokeEllipse(in: a.rect)
    }

    private static func draw(_ a: Annotation, context: CGContext) {
        let color = (a.style.color.usingColorSpace(.sRGB) ?? a.style.color).cgColor
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(max(0.5, a.style.lineWidth))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        switch a.tool {
        case .line:
            if a.style.dashed { context.setLineDash(phase: 0, lengths: [a.style.lineWidth * 3, a.style.lineWidth * 2]) }
            context.move(to: a.start); context.addLine(to: a.end); context.strokePath()
        case .highlight:
            context.setFillColor(color.copy(alpha: 0.38) ?? color); context.fill(a.rect)
        case .spotlight:
            guard !a.rect.isEmpty else { return }
            context.setFillColor(CGColor(gray: 0, alpha: 0.55))
            context.addRect(context.boundingBoxOfClipPath); context.addRect(a.rect); context.fillPath(using: .evenOdd)
        case .magnifier: break
        case .rectangle: context.stroke(a.rect)
        case .ellipse: context.strokeEllipse(in: a.rect)
        case .redact:
            // Redaction always overwrites source pixels with an opaque solid color.
            context.setShouldAntialias(false)
            context.setBlendMode(.copy)
            context.setFillColor((a.style.color.usingColorSpace(.sRGB) ?? .black).withAlphaComponent(1).cgColor)
            context.fill(a.rect)
        case .arrow:
            let dx = a.end.x - a.start.x, dy = a.end.y - a.start.y
            let length = hypot(dx, dy)
            guard length > 0 else { return }
            let head = min(length * 0.65, max(12, a.style.lineWidth * 4))
            let ux = dx / length, uy = dy / length
            let base = CGPoint(x: a.end.x - ux * head, y: a.end.y - uy * head)
            if a.style.doubleArrow {
                let tail = CGPoint(x: a.start.x + ux * head, y: a.start.y + uy * head)
                context.move(to: a.start)
                context.addLine(to: CGPoint(x: tail.x - uy * head * 0.45, y: tail.y + ux * head * 0.45))
                context.addLine(to: CGPoint(x: tail.x + uy * head * 0.45, y: tail.y - ux * head * 0.45))
                context.closePath(); context.fillPath(); context.move(to: tail)
            } else { context.move(to: a.start) }
            context.addLine(to: base)
            context.strokePath()
            context.move(to: a.end)
            context.addLine(to: CGPoint(x: base.x - uy * head * 0.45, y: base.y + ux * head * 0.45))
            context.addLine(to: CGPoint(x: base.x + uy * head * 0.45, y: base.y - ux * head * 0.45))
            context.closePath()
            context.fillPath()
        case .pen:
            guard let first = a.points.first else { return }
            if a.points.count == 1 {
                let r = max(0.5, a.style.lineWidth) / 2
                context.fillEllipse(in: CGRect(x: first.x - r, y: first.y - r, width: r * 2, height: r * 2))
            } else {
                context.move(to: first)
                for point in a.points.dropFirst() { context.addLine(to: point) }
                context.strokePath()
            }
        case .text:
            drawText(a.text, origin: a.start, size: a.style.fontSize, color: a.style.color, context: context)
        case .number:
            context.fillEllipse(in: a.bounds)
            let text = "\(a.number)"
            let font = NSFont.systemFont(ofSize: a.style.fontSize, weight: .bold)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
            let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            context.saveGState()
            context.translateBy(x: a.start.x, y: a.start.y)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: -box.midX, y: -box.midY)
            // Foreground attribute ensures CoreText uses white rather than inherited stroke color.
            let whiteLine = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white]))
            CTLineDraw(whiteLine, context)
            context.restoreGState()
        case .select, .mosaic: break
        }
    }

    private static func drawText(_ text: String, origin: CGPoint, size: CGFloat, color: NSColor, context: CGContext) {
        let font = NSFont.systemFont(ofSize: size, weight: .semibold)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            let attributed = NSAttributedString(string: line, attributes: [.font: font, .foregroundColor: color])
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y + CGFloat(index) * lineHeight + font.ascender)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(CTLineCreateWithAttributedString(attributed), context)
            context.restoreGState()
        }
    }
}
