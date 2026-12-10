import AppKit

@MainActor
final class ColorResultWindowController: NSWindowController {
    init(color: NSColor) {
        let rgb = color.usingColorSpace(.sRGB) ?? color
        func component(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        let hex = String(format: "#%02X%02X%02X", component(rgb.redComponent), component(rgb.greenComponent), component(rgb.blueComponent))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 320), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "屏幕取色"
        window.isReleasedWhenClosed = false
        SnapTheme.configure(window)
        super.init(window: window)

        let content = NSView()
        window.contentView = content
        let heading = SnapTheme.sectionTitle("屏幕取色", subtitle: "留住屏幕上的这一抹色彩。")
        let panel = SnapPanelView()
        let swatch = NSView()
        swatch.wantsLayer = true
        swatch.layer?.backgroundColor = rgb.cgColor
        swatch.layer?.cornerRadius = 9
        swatch.layer?.borderWidth = 1
        swatch.layer?.borderColor = NSColor.black.withAlphaComponent(0.08).cgColor
        swatch.setAccessibilityLabel("所选颜色 \(hex)")
        let value = NSTextField(string: hex)
        value.font = .monospacedSystemFont(ofSize: 24, weight: .medium)
        value.isEditable = false
        value.isSelectable = true
        value.isBezeled = false
        value.drawsBackground = false
        value.alignment = .center
        let components = NSTextField(labelWithString: String(format: "RGB  %d, %d, %d", component(rgb.redComponent), component(rgb.greenComponent), component(rgb.blueComponent)))
        components.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        components.textColor = .secondaryLabelColor
        let button = NSButton(title: "复制 HEX", target: self, action: #selector(copyHex))
        button.identifier = NSUserInterfaceItemIdentifier(hex)
        button.bezelStyle = .rounded
        button.bezelColor = SnapTheme.accentNS
        for view in [heading, panel, button] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        for view in [swatch, value, components] {
            view.translatesAutoresizingMaskIntoConstraints = false
            panel.addSubview(view)
        }
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            heading.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            panel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            panel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            panel.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 16),
            swatch.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 14),
            swatch.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -14),
            swatch.topAnchor.constraint(equalTo: panel.topAnchor, constant: 14),
            swatch.heightAnchor.constraint(greaterThanOrEqualToConstant: 66),
            value.topAnchor.constraint(equalTo: swatch.bottomAnchor, constant: 12),
            value.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 12),
            value.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -12),
            components.topAnchor.constraint(equalTo: value.bottomAnchor, constant: 5),
            components.centerXAnchor.constraint(equalTo: panel.centerXAnchor),
            components.bottomAnchor.constraint(equalTo: panel.bottomAnchor, constant: -14),
            button.topAnchor.constraint(equalTo: panel.bottomAnchor, constant: 14),
            button.trailingAnchor.constraint(equalTo: panel.trailingAnchor),
            button.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16)
        ])
        window.center()
    }
    required init?(coder: NSCoder) { nil }
    @objc private func copyHex(_ sender: NSButton) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(sender.identifier?.rawValue ?? "", forType: .string); sender.title = "已复制" }
}
