import AppKit
import UniformTypeIdentifiers

@MainActor
enum ProductivityWindowSupport {
    static func copy(text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    static func save(text: String, for window: NSWindow) {
        save(data: Data(text.utf8), type: .plainText, filename: "识别结果.txt", for: window)
    }

    private static func save(data: Data, type: UTType, filename: String, for window: NSWindow) {
        let panel = NSSavePanel()
        panel.title = "保存文件"
        panel.prompt = "保存"
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = filename
        NSApp.activate(ignoringOtherApps: true)
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                showError("保存失败：\(error.localizedDescription)", for: window)
            }
        }
    }

    static func showError(_ message: String, for window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = "操作未完成"
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
