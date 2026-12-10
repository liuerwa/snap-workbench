import AppKit

@MainActor
final class ColorResultWindowController: NSWindowController {
    init(color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        func component(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        let hex = String(format: "#%02X%02X%02X", component(rgb.redComponent), component(rgb.greenComponent), component(rgb.blueComponent))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 210), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "屏幕取色"; window.center(); window.isReleasedWhenClosed = false
        super.init(window: window)
        let swatch = NSView(); swatch.wantsLayer = true; swatch.layer?.backgroundColor = rgb.cgColor; swatch.layer?.cornerRadius = 10
        swatch.heightAnchor.constraint(equalToConstant: 60).isActive = true
        let value = NSTextField(string: hex); value.font = .monospacedSystemFont(ofSize: 22, weight: .medium); value.isEditable = false; value.isSelectable = true; value.isBezeled = false; value.drawsBackground = false; value.alignment = .center
        let components = NSTextField(labelWithString: String(format: "RGB  %d, %d, %d", component(rgb.redComponent), component(rgb.greenComponent), component(rgb.blueComponent)))
        let button = NSButton(title: "复制 HEX", target: nil, action: nil)
        button.target = self; button.action = #selector(copyHex); button.identifier = NSUserInterfaceItemIdentifier(hex)
        let stack = NSStackView(views: [swatch, value, components, button]); stack.orientation = .vertical; stack.spacing = 10; stack.alignment = .centerX
        window.contentView = stack; stack.edgeInsets = NSEdgeInsets(top: 18, left: 24, bottom: 18, right: 24)
        swatch.widthAnchor.constraint(equalToConstant: 300).isActive = true
    }
    required init?(coder: NSCoder) { nil }
    @objc private func copyHex(_ sender: NSButton) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(sender.identifier?.rawValue ?? "", forType: .string); sender.title = "已复制" }
}
