import AppKit

/// Applied once, after the annotation renderer. OCR and scrolling always use unadorned pixels.
struct CaptureEffects {
    var radius: CGFloat
    var shadow: CGFloat
    var framed: Bool
    var darkFrame: Bool
    var padding: CGFloat
    var frameKind: String
    var shadowColor: NSColor
    static func color(_ hex: String) -> NSColor {
        let value = Int(hex, radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    init(framed: Bool, defaults: UserDefaults = .standard) {
        frameKind = defaults.string(forKey: "frameKind") ?? "window"
        shadowColor = Self.color(defaults.string(forKey: "shadowColor") ?? "000000")
        radius = max(0, min(50, defaults.double(forKey: "captureRadius")))
        shadow = defaults.bool(forKey: "captureShadow") ? min(50, max(0, defaults.object(forKey: "shadowSize") as? Double ?? 18)) : 0
        self.framed = framed
        darkFrame = defaults.bool(forKey: "darkFrame")
        padding = framed ? min(80, max(0, defaults.object(forKey: "framePadding") as? Double ?? 32)) : 0
    }

    @MainActor func apply(to image: NSImage) throws -> NSImage {
        guard radius > 0 || shadow > 0 || framed else { return image }
        guard let cg = image.bitmapCGImage, image.size.width > 0, image.size.height > 0 else { throw AnnotationRenderError.invalidImage }
        let scale = CGFloat(cg.width) / image.size.width
        let inset = ceil(max(shadow * 2, padding) * scale) / scale
        let device = framed && ["laptop", "desktop"].contains(frameKind)
        let border: CGFloat = device ? 13 : 0
        let foot: CGFloat = device ? (frameKind == "desktop" ? 68 : 14) : 0
        let side: CGFloat = device && frameKind == "laptop" ? 32 : 0
        let bar: CGFloat = framed && !device ? 30 : 0
        let size = CGSize(width: image.size.width + (inset + border + side) * 2, height: image.size.height + bar + foot + (inset + border) * 2)
        guard let ctx = CGContext(data: nil, width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded()),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw AnnotationRenderError.allocationFailed }
        ctx.scaleBy(x: scale, y: scale)
        if framed {
            let colors = [CGColor(red: 0.27, green: 0.33, blue: 0.8, alpha: 1), CGColor(red: 0.42, green: 0.82, blue: 0.97, alpha: 1)]
            if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil) {
                ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            }
        }
        let body = CGRect(origin: CGPoint(x: inset + border + side, y: inset + border + foot), size: image.size)
        let frame = CGRect(x: inset + side, y: inset + foot, width: body.width + border * 2, height: body.height + border * 2 + bar)
        if device {
            ctx.setFillColor(CGColor(gray: darkFrame ? 0.26 : 0.85, alpha: 1))
            func metal(_ rect: CGRect, radius: CGFloat) {
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.fillPath()
            }
            if frameKind == "desktop" {
                let width = min(frame.width * 0.35, 120)
                metal(CGRect(x: frame.midX - width / 2, y: inset + 5, width: width, height: foot), radius: 3)
                metal(CGRect(x: frame.midX - width, y: inset, width: width * 2, height: 8), radius: 4)
            } else {
                metal(CGRect(x: inset, y: inset, width: size.width - inset * 2, height: foot + 2), radius: 8)
            }
        }
        let r = min(framed ? max(9, radius) : radius, device ? border : min(frame.width, frame.height) / 2)
        let path = CGPath(roundedRect: frame, cornerWidth: r, cornerHeight: r, transform: nil)
        if shadow > 0 {
            ctx.saveGState()
            ctx.setShadow(offset: .zero, blur: shadow * scale, color: shadowColor.withAlphaComponent(0.55).cgColor)
            ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.addPath(path); ctx.fillPath(); ctx.restoreGState()
        }
        ctx.addPath(path); ctx.clip()
        if device {
            ctx.setFillColor(CGColor(gray: 0.07, alpha: 1)); ctx.fill(frame)
            ctx.setFillColor(CGColor(gray: 0.23, alpha: 1)); ctx.fillEllipse(in: CGRect(x: frame.midX - 2, y: frame.maxY - 8, width: 4, height: 4))
        } else if framed {
            ctx.setFillColor(CGColor(gray: darkFrame ? 0.16 : 0.96, alpha: 1)); ctx.fill(frame)
            for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() where frame.width >= 68 {
                ctx.setFillColor(color.cgColor)
                ctx.fillEllipse(in: CGRect(x: inset + 11 + CGFloat(index) * 17, y: body.maxY + 10, width: 10, height: 10))
            }
        }
        ctx.draw(cg, in: body)
        guard let output = ctx.makeImage() else { throw AnnotationRenderError.allocationFailed }
        return NSImage(cgImage: output, size: size)
    }
}
