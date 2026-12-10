import AppKit

@MainActor
final class OCRResultWindowController: NSWindowController, NSTextViewDelegate {
    private let textView = NSTextView()
    private let statusLabel = NSTextField(labelWithString: "")
    var text: String { textView.string }

    init(text: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "文字识别结果"
        window.minSize = NSSize(width: 420, height: 280)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildContent(in: window, text: text)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("不支持从归档创建文字识别窗口") }

    private func buildContent(in window: NSWindow, text: String) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = .systemFont(ofSize: 15)
        textView.textContainerInset = NSSize(width: 12, height: 12)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 640, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text
        textView.delegate = self
        scroll.documentView = textView
        let copy = NSButton(title: "复制全文", target: self, action: #selector(copyText))
        let save = NSButton(title: "保存文本…", target: self, action: #selector(saveText))
        let buttons = NSStackView(views: [statusLabel, NSView(), copy, save])
        buttons.orientation = .horizontal
        buttons.spacing = 10
        statusLabel.textColor = .secondaryLabelColor
        let content = NSView()
        window.contentView = content
        for view in [scroll, buttons] { view.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(view) }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            scroll.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            scroll.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        ])
        updateStatus()
    }

    func textDidChange(_ notification: Notification) { updateStatus() }
    private func updateStatus() {
        statusLabel.stringValue = textView.string.isEmpty ? "未识别到文字，可在此编辑。" : "\(textView.string.count) 字，可编辑"
    }
    @objc private func copyText() { ProductivityWindowSupport.copy(text: textView.string) }
    @objc private func saveText() { if let window { ProductivityWindowSupport.save(text: textView.string, for: window) } }
}
