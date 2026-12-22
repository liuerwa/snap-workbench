import AppKit
import UniformTypeIdentifiers

@MainActor
enum ImageFileService {
    static var preferredExtension: String {
        let ext = UserDefaults.standard.string(forKey: "captureFormat") ?? "png"
        return ["jpg", "tiff"].contains(ext) ? ext : "png"
    }
    static func copy(_ image: NSImage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        if let data = image.pngData { NSPasteboard.general.setData(data, forType: .png) }
    }
    static func save(_ image: NSImage) throws {
        let panel = NSSavePanel()
        panel.title = "保存截图"; panel.allowedContentTypes = [.png, .jpeg, .tiff]
        panel.nameFieldStringValue = "Snap-\(timestamp()).\(preferredExtension)"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        if let path = UserDefaults.standard.string(forKey: "saveDirectory"), !path.isEmpty { panel.directoryURL = URL(fileURLWithPath: path) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try encoded(image, ext: url.pathExtension).write(to: url, options: .atomic)
        if UserDefaults.standard.bool(forKey: "copyOnSave") { copy(image) }
        UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: "saveDirectory")
    }
    static func saveAutomatically(_ image: NSImage) throws -> URL {
        let path = UserDefaults.standard.string(forKey: "saveDirectory") ?? ""
        let folder = path.isEmpty ? FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0] : URL(fileURLWithPath: path)
        let url = folder.appendingPathComponent("Snap-\(timestamp())-\(UUID().uuidString.prefix(6)).\(preferredExtension)")
        try encoded(image, ext: preferredExtension).write(to: url, options: .withoutOverwriting)
        return url
    }
    static func openSaved(_ url: URL) async throws {
        let path = UserDefaults.standard.string(forKey: "captureOpenApp") ?? ""
        if path == "finder" { NSWorkspace.shared.activateFileViewerSelecting([url]); return }
        let app = path.isEmpty ? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") : URL(fileURLWithPath: path)
        guard let app else { throw AppError.message("已保存，但未找到打开图片的应用。") }
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
    }
    static func encoded(_ image: NSImage, ext: String, defaults: UserDefaults = .standard) throws -> Data {
        guard let cg = image.bitmapCGImage else { throw AppError.message("无法读取图片像素。") }
        let type: NSBitmapImageRep.FileType
        switch ext.lowercased() {
        case "jpg", "jpeg": type = .jpeg
        case "tif", "tiff": type = .tiff
        case "png": type = .png
        default: throw AppError.message("请使用 PNG、JPEG 或 TIFF 扩展名。")
        }
        let output: CGImage
        let standard = defaults.bool(forKey: "standardResolution")
        let width = standard ? max(1, Int(min(CGFloat(cg.width), image.size.width).rounded())) : cg.width
        let height = standard ? max(1, Int(min(CGFloat(cg.height), image.size.height).rounded())) : cg.height
        let convert = type == .jpeg || defaults.bool(forKey: "exportSRGB")
        if convert || width != cg.width || height != cg.height {
            let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
            let space = !convert && cg.colorSpace?.model == .rgb ? cg.colorSpace ?? rgb : rgb
            let alpha: CGImageAlphaInfo = type == .jpeg ? .noneSkipLast : .premultipliedLast
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: alpha.rawValue) else { throw AnnotationRenderError.allocationFailed }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            if type == .jpeg { context.setFillColor(NSColor.white.cgColor); context.fill(rect) }
            context.interpolationQuality = .high
            context.draw(cg, in: rect)
            guard let converted = context.makeImage() else { throw AnnotationRenderError.allocationFailed }
            output = converted
        } else { output = cg }
        let quality = defaults.object(forKey: "jpegQuality") as? Double ?? 0.94
        guard let data = NSBitmapImageRep(cgImage: output).representation(using: type, properties: type == .jpeg ? [.compressionFactor: quality] : [:]) else {
            throw AppError.message("图片编码失败。")
        }
        return data
    }
    static func timestamp() -> String { let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd-HHmmss"; return formatter.string(from: Date()) }
}
