import AppKit

/// The owner should retain this controller for the lifetime of the editor window.
/// Each action receives a fresh flattened image at the original pixel dimensions.
@MainActor
final class AnnotationEditorWindowController: NSWindowController, NSWindowDelegate {
    private let onAction: (ImageAction, NSImage) -> Void
    private var annotationDocument: AnnotationDocument?
    private var canvas: AnnotationCanvasView?
    private let scrollView = NSScrollView()
    private let zoomLabel = NSTextField(labelWithString: "100%")
    private let undoButton = NSButton(title: "撤销", target: nil, action: nil)
    private let redoButton = NSButton(title: "重做", target: nil, action: nil)
    private let colorWell = NSColorWell()
    private let widthPicker = NSPopUpButton()
    private var toolButtons: [NSButton] = []
    private var fitting = true
    private var didShow = false

    init(image: NSImage, onAction: @escaping (ImageAction, NSImage) -> Void) {
        self.onAction = onAction
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 780),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "截图标注"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 860, height: 460)
        window.delegate = self
        window.center()
        do {
            let document = try AnnotationDocument(image: image)
            self.annotationDocument = document
            let canvas = AnnotationCanvasView(document: document)
            self.canvas = canvas
            buildInterface(window: window, canvas: canvas)
            document.onChange = { [weak self] in
                self?.canvas?.refresh()
                self?.updateHistoryButtons()
            }
            canvas.onSelectionChange = { [weak self] selected in
                guard let self, let selected else { return }
                self.colorWell.color = selected.style.color
                self.widthPicker.selectItem(withTitle: String(format: "%.0f", selected.style.lineWidth))
            }
            canvas.onExport = { [weak self] action in self?.export(action) }
            canvas.onZoomRequest = { [weak self] zoom in self?.setZoom(zoom) }
            canvas.onTextRequest = { [weak self] point, existing in self?.requestText(at: point, existing: existing) }
            canvas.onEscape = { [weak self] in self?.close() }
            canvas.onError = { [weak self] error in self?.showError(error) }
            updateHistoryButtons()
        } catch {
            let label = NSTextField(wrappingLabelWithString: error.localizedDescription)
            label.alignment = .center
            label.frame = NSRect(x: 30, y: 30, width: 600, height: 100)
            window.contentView = label
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        window?.makeKeyAndOrderFront(sender)
        window?.makeFirstResponder(canvas)
        if !didShow {
            didShow = true
            window?.contentView?.layoutSubtreeIfNeeded()
            setZoom(nil)
        }
    }

    private func buildInterface(window: NSWindow, canvas: AnnotationCanvasView) {
        let content = NSView()
        window.contentView = content
        let tools = NSStackView()
        tools.orientation = .horizontal
        tools.spacing = 5
        tools.alignment = .centerY
        for (index, tool) in AnnotationTool.allCases.enumerated() {
            let button = NSButton(title: tool.title, target: self, action: #selector(selectTool(_:)))
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .rounded
            button.tag = index
            button.state = tool == .select ? .on : .off
            button.toolTip = tool == .select ? "选择并拖动标注；双击文字可编辑" : "绘制\(tool.title)"
            toolButtons.append(button)
            tools.addArrangedSubview(button)
        }
        tools.addArrangedSubview(NSTextField(labelWithString: "颜色"))
        colorWell.color = .systemRed
        colorWell.target = self
        colorWell.action = #selector(changeColor(_:))
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.widthAnchor.constraint(equalToConstant: 40).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 26).isActive = true
        colorWell.toolTip = "标注颜色；遮挡始终使用不透明颜色"
        tools.addArrangedSubview(colorWell)
        tools.addArrangedSubview(NSTextField(labelWithString: "线宽"))
        widthPicker.addItems(withTitles: ["1", "2", "3", "5", "8", "12", "20"])
        widthPicker.selectItem(withTitle: "3")
        widthPicker.target = self
        widthPicker.action = #selector(changeWidth(_:))
        widthPicker.toolTip = "线宽（图片点）；同时调整文字和序号大小"
        tools.addArrangedSubview(widthPicker)

        let actions = NSStackView()
        actions.orientation = .horizontal
        actions.spacing = 8
        undoButton.target = self
        undoButton.action = #selector(undoEdit(_:))
        undoButton.toolTip = "撤销 ⌘Z"
        redoButton.target = self
        redoButton.action = #selector(redoEdit(_:))
        redoButton.toolTip = "重做 ⇧⌘Z"
        actions.addArrangedSubview(undoButton)
        actions.addArrangedSubview(redoButton)
        actions.addArrangedSubview(button("−", action: #selector(zoomOut(_:))))
        zoomLabel.alignment = .center
        zoomLabel.widthAnchor.constraint(equalToConstant: 58).isActive = true
        actions.addArrangedSubview(zoomLabel)
        actions.addArrangedSubview(button("+", action: #selector(zoomIn(_:))))
        actions.addArrangedSubview(button("适配", action: #selector(fitImage(_:))))
        actions.addArrangedSubview(button("100%", action: #selector(actualSize(_:))))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        actions.addArrangedSubview(spacer)
        for (index, title) in ["复制 ⌘C", "保存 ⌘S", "贴图", "识别文字"].enumerated() {
            let actionButton = button(title, action: #selector(actionClicked(_:)))
            actionButton.tag = index
            actions.addArrangedSubview(actionButton)
        }

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(calibratedWhite: 0.15, alpha: 1)
        scrollView.documentView = canvas
        let help = NSTextField(labelWithString: "拖动绘制 · 选择后拖动移动 · 双击编辑文字 · Delete 删除 · Esc 取消/关闭")
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        for view in [tools, actions, scrollView, help] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            tools.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            tools.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            tools.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -12),
            actions.topAnchor.constraint(equalTo: tools.bottomAnchor, constant: 8),
            actions.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            actions.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            scrollView.topAnchor.constraint(equalTo: actions.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            help.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 6),
            help.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            help.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6)
        ])
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    @objc private func selectTool(_ sender: NSButton) {
        canvas?.tool = AnnotationTool.allCases[sender.tag]
        for button in toolButtons { button.state = button === sender ? .on : .off }
        window?.makeFirstResponder(canvas)
    }
    @objc private func changeColor(_ sender: NSColorWell) {
        canvas?.updateSelectedStyle { $0.color = sender.color }
        window?.makeFirstResponder(canvas)
    }
    @objc private func changeWidth(_ sender: NSPopUpButton) {
        let width = CGFloat(Double(sender.titleOfSelectedItem ?? "3") ?? 3)
        canvas?.updateSelectedStyle { $0.lineWidth = width; $0.fontSize = max(16, width * 4 + 12) }
        window?.makeFirstResponder(canvas)
    }
    @objc private func undoEdit(_ sender: Any?) { canvas?.cancelGesture(); annotationDocument?.undo(); window?.makeFirstResponder(canvas) }
    @objc private func redoEdit(_ sender: Any?) { canvas?.cancelGesture(); annotationDocument?.redo(); window?.makeFirstResponder(canvas) }
    @objc private func zoomIn(_ sender: Any?) { setZoom((canvas?.zoom ?? 1) * 1.25) }
    @objc private func zoomOut(_ sender: Any?) { setZoom((canvas?.zoom ?? 1) / 1.25) }
    @objc private func fitImage(_ sender: Any?) { setZoom(nil) }
    @objc private func actualSize(_ sender: Any?) { setZoom(1) }
    @objc private func actionClicked(_ sender: NSButton) {
        let actions: [ImageAction] = [.copy, .save, .pin, .ocr]
        export(actions[sender.tag])
    }
    private func updateHistoryButtons() {
        undoButton.isEnabled = annotationDocument?.canUndo ?? false
        redoButton.isEnabled = annotationDocument?.canRedo ?? false
    }

    private func setZoom(_ requested: CGFloat?) {
        guard let canvas, let annotationDocument else { return }
        let viewport = scrollView.contentSize
        guard viewport.width > 0, viewport.height > 0 else { return }
        let center = canvas.imagePoint(from: CGPoint(x: scrollView.contentView.bounds.midX, y: scrollView.contentView.bounds.midY))
        fitting = requested == nil
        let value = requested ?? min((viewport.width - 24) / annotationDocument.imageSize.width, (viewport.height - 24) / annotationDocument.imageSize.height)
        canvas.layoutCanvas(viewport: viewport, zoom: value)
        zoomLabel.stringValue = String(format: "%.0f%%", canvas.zoom * 100)
        let target = canvas.viewPoint(from: center)
        let origin = fitting ? CGPoint.zero : CGPoint(x: target.x - viewport.width / 2, y: target.y - viewport.height / 2)
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        window?.invalidateCursorRects(for: canvas)
    }
    func windowDidResize(_ notification: Notification) { setZoom(fitting ? nil : canvas?.zoom) }

    private func export(_ action: ImageAction) {
        guard let annotationDocument else { return }
        // Commit/cancel transient interaction before exporting; selection chrome is never rendered.
        canvas?.cancelGesture()
        do { onAction(action, try annotationDocument.renderedImage()) }
        catch { showError(error) }
    }

    private func requestText(at point: CGPoint, existing: Annotation?) {
        guard let window, let canvas else { return }
        let alert = NSAlert()
        alert.messageText = existing == nil ? "添加文字" : "编辑文字"
        alert.informativeText = "输入标注内容。可通过颜色和线宽调整文字样式。"
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(string: existing?.text ?? "")
        field.placeholderString = "输入文字"
        field.frame = NSRect(x: 0, y: 0, width: 360, height: 28)
        alert.accessoryView = field
        let textStyle = canvas.style
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            defer { self.window?.makeFirstResponder(self.canvas) }
            guard response == .alertFirstButtonReturn else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            if var annotation = existing {
                annotation.text = text
                self.annotationDocument?.replace(annotation)
            } else {
                self.annotationDocument?.add(Annotation(tool: .text, start: point, text: text, style: textStyle))
            }
        }
        alert.window.makeFirstResponder(field)
    }

    private func showError(_ error: Error) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert(error: error)
        alert.beginSheetModal(for: window)
    }
}
