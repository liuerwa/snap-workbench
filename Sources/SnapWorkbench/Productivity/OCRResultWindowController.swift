import AppKit
import SwiftUI
import Translation

@MainActor
private final class TranslationState: ObservableObject {
    @Published var text = ""
    @Published var presented = false
}

@available(macOS 14.4, *)
private struct TranslationButton: View {
    @ObservedObject var state: TranslationState
    var body: some View {
        Button("翻译") { state.presented = true }
            .disabled(state.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .translationPresentation(isPresented: $state.presented, text: state.text)
    }
}

@MainActor
final class OCRResultWindowController: NSWindowController, NSTextViewDelegate {
    private let translation = TranslationState()
    func showTranslation() {
        guard !translation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        DispatchQueue.main.async { [weak self] in self?.translation.presented = true }
    }
    private let textView = NSTextView()
    private let statusLabel = NSTextField(labelWithString: "")
    var text: String { textView.string }

    init(text: String) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 480),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "文字识别结果"
        window.minSize = NSSize(width: 420, height: 280)
        window.isReleasedWhenClosed = false
        SnapTheme.configure(window)
        super.init(window: window)
        buildContent(in: window, text: text)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("不支持从归档创建文字识别窗口") }

    private func buildContent(in window: NSWindow, text: String) {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 14
        scroll.layer?.borderWidth = 1
        scroll.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        scroll.layer?.masksToBounds = true
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.font = .systemFont(ofSize: 15)
        textView.backgroundColor = .textBackgroundColor
        textView.insertionPointColor = SnapTheme.accentNS
        textView.textContainerInset = NSSize(width: 16, height: 14)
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
        copy.bezelStyle = .rounded
        copy.bezelColor = SnapTheme.accentNS
        save.bezelStyle = .rounded
        let join = NSButton(title: "去除换行", target: self, action: #selector(joinLines))
        let buttons = NSStackView(views: [NSView(), join, save, copy])
        if #available(macOS 14.4, *) {
            buttons.insertArrangedSubview(NSHostingView(rootView: TranslationButton(state: translation)), at: 1)
        }
        buttons.orientation = .horizontal
        buttons.spacing = 10
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let heading = SnapTheme.sectionTitle("文字识别结果", subtitle: "提取的文字可直接编辑、复制或保存。")
        let content = NSView()
        window.contentView = content
        for view in [heading, scroll, statusLabel, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            heading.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            heading.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: heading.bottomAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: statusLabel.topAnchor, constant: -10),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            statusLabel.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 2),
            statusLabel.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -2),
            buttons.topAnchor.constraint(equalTo: statusLabel.bottomAnchor, constant: 4),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12)
        ])
        updateStatus()
    }

    func append(_ value: String) {
        guard !value.isEmpty else { return }
        textView.string += (textView.string.isEmpty ? "" : "\n") + value
        textView.scrollToEndOfDocument(nil)
        updateStatus()
    }
    func textDidChange(_ notification: Notification) { updateStatus() }
    private func updateStatus() {
        translation.text = textView.string
        statusLabel.stringValue = textView.string.isEmpty ? "未识别到文字，可在此编辑。" : "\(textView.string.count) 字，可编辑"
    }
    @objc private func joinLines() {
        textView.insertText(textView.string.split(whereSeparator: \.isNewline).joined(separator: " "), replacementRange: NSRange(location: 0, length: textView.string.utf16.count))
        updateStatus()
    }
    @objc private func copyText() { ProductivityWindowSupport.copy(text: textView.string) }
    @objc private func saveText() { if let window { ProductivityWindowSupport.save(text: textView.string, for: window) } }
}
