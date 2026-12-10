import AppKit
import UniformTypeIdentifiers

@MainActor
enum ImageFileService {
    static func copy(_ image: NSImage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
        if let data = image.pngData { NSPasteboard.general.setData(data, forType: .png) }
    }
    static func save(_ image: NSImage) throws {
        let panel = NSSavePanel()
        panel.title = "保存截图"; panel.allowedContentTypes = [.png, .jpeg]
        panel.nameFieldStringValue = "Snap-\(timestamp()).png"
        panel.canCreateDirectories = true
        if let path = UserDefaults.standard.string(forKey: "saveDirectory") { panel.directoryURL = URL(fileURLWithPath: path) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let cg = image.bitmapCGImage else { throw AppError.message("无法读取图片像素。") }
        let type: NSBitmapImageRep.FileType = ["jpg", "jpeg"].contains(url.pathExtension.lowercased()) ? .jpeg : .png
        let output: CGImage
        if type == .jpeg, let context = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            context.setFillColor(NSColor.white.cgColor); context.fill(CGRect(x: 0, y: 0, width: cg.width, height: cg.height)); context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height)); output = context.makeImage() ?? cg
        } else { output = cg }
        guard let data = NSBitmapImageRep(cgImage: output).representation(using: type, properties: [.compressionFactor: 0.94]) else { throw AppError.message("图片编码失败。") }
        try data.write(to: url, options: .atomic)
        UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: "saveDirectory")
    }
    static func timestamp() -> String { let formatter = DateFormatter(); formatter.dateFormat = "yyyy-MM-dd-HHmmss"; return formatter.string(from: Date()) }
}
