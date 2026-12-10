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
        SnapTheme.configure(window)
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

        let title = NSTextField(labelWithString: "截图标注")
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        let history = horizontalStack(spacing: 6)
        undoButton.target = self
        undoButton.action = #selector(undoEdit(_:))
        undoButton.toolTip = "撤销 ⌘Z"
        redoButton.target = self
        redoButton.action = #selector(redoEdit(_:))
        redoButton.toolTip = "重做 ⇧⌘Z"
        for (control, symbol) in [(undoButton, "arrow.uturn.backward"), (redoButton, "arrow.uturn.forward")] {
            styleButton(control, symbol: symbol)
            history.addArrangedSubview(control)
        }
        let toolbar = horizontalStack(spacing: 18)
        toolbar.addArrangedSubview(title)
        toolbar.addArrangedSubview(history)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toolbar.addArrangedSubview(spacer)
        let exports = horizontalStack(spacing: 8)
        let exportSymbols = ["doc.on.doc", "square.and.arrow.down", "pin", "text.viewfinder"]
        for (index, title) in ["复制", "保存", "贴图", "识别文字"].enumerated() {
            let actionButton = button(title, action: #selector(actionClicked(_:)))
            actionButton.tag = index
            actionButton.identifier = NSUserInterfaceItemIdentifier("editor.\(["copy", "save", "pin", "ocr"][index])")
            styleButton(actionButton, symbol: exportSymbols[index])
            actionButton.toolTip = ["复制 ⌘C", "保存 ⌘S", "贴图", "识别文字"][index]
            if index == 1 { actionButton.bezelColor = SnapTheme.accentNS }
            exports.addArrangedSubview(actionButton)
        }
        toolbar.addArrangedSubview(exports)

        let sidebar = NSVisualEffectView()
        sidebar.material = .sidebar
        sidebar.blendingMode = .behindWindow
        let sidebarScroll = NSScrollView()
        sidebarScroll.drawsBackground = false
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.autohidesScrollers = true
        sidebarScroll.scrollerStyle = .overlay
        sidebarScroll.borderType = .noBorder
        let settings = AnnotationSidebarStackView()
        settings.orientation = .vertical
        settings.alignment = .leading
        settings.spacing = 20
        settings.edgeInsets = NSEdgeInsets(top: 22, left: 18, bottom: 22, right: 18)
        sidebarScroll.documentView = settings
        sidebarScroll.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(sidebarScroll)
        settings.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            sidebarScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor),
            sidebarScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarScroll.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarScroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            settings.leadingAnchor.constraint(equalTo: sidebarScroll.contentView.leadingAnchor),
            settings.topAnchor.constraint(equalTo: sidebarScroll.contentView.topAnchor),
            settings.widthAnchor.constraint(equalTo: sidebarScroll.contentView.widthAnchor)
        ])
        let heading = SnapTheme.sectionTitle("标注工具", subtitle: "选择工具，在画布上拖动绘制")
        settings.addArrangedSubview(heading)

        let tools = NSStackView()
        tools.orientation = .vertical
        tools.alignment = .leading
        tools.spacing = 8
        let toolSymbols = ["cursorarrow", "rectangle", "oval", "arrow.up.right", "pencil.tip", "textformat", "number.circle", "square.grid.3x3.fill", "rectangle.fill"]
        var toolRow = horizontalStack(spacing: 8)
        for (index, tool) in AnnotationTool.allCases.enumerated() {
            if index.isMultiple(of: 2) {
                toolRow = horizontalStack(spacing: 8)
                tools.addArrangedSubview(toolRow)
                toolRow.widthAnchor.constraint(equalTo: tools.widthAnchor).isActive = true
            }
            let control = button(tool.title, action: #selector(selectTool(_:)))
            control.setButtonType(.pushOnPushOff)
            styleButton(control, symbol: toolSymbols[index])
            control.tag = index
            control.state = tool == .select ? .on : .off
            control.contentTintColor = tool == .select ? SnapTheme.accentNS : .labelColor
            control.toolTip = tool == .select ? "选择并拖动标注；双击文字可编辑" : "绘制\(tool.title)"
            control.heightAnchor.constraint(equalToConstant: 34).isActive = true
            toolButtons.append(control)
            toolRow.addArrangedSubview(control)
            control.widthAnchor.constraint(equalTo: tools.widthAnchor, multiplier: 0.5, constant: -4).isActive = true
        }
        let toolGroup = group("绘制工具", content: tools)
        settings.addArrangedSubview(toolGroup)

        colorWell.color = .systemRed
        colorWell.target = self
        colorWell.action = #selector(changeColor(_:))
        colorWell.toolTip = "标注颜色；遮挡始终使用不透明颜色"
        colorWell.translatesAutoresizingMaskIntoConstraints = false
        colorWell.widthAnchor.constraint(equalToConstant: 48).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 28).isActive = true
        widthPicker.addItems(withTitles: ["1", "2", "3", "5", "8", "12", "20"])
        widthPicker.selectItem(withTitle: "3")
        widthPicker.target = self
        widthPicker.action = #selector(changeWidth(_:))
        widthPicker.font = .systemFont(ofSize: 12)
        widthPicker.toolTip = "线宽（图片点）；同时调整文字和序号大小"
        widthPicker.widthAnchor.constraint(equalToConstant: 74).isActive = true
        let style = NSStackView()
        style.orientation = .vertical
        style.alignment = .leading
        style.spacing = 14
        for (label, control) in [("颜色", colorWell as NSView), ("线宽", widthPicker as NSView)] {
            let row = horizontalStack(spacing: 12)
            let caption = NSTextField(labelWithString: label)
            caption.font = .systemFont(ofSize: 12)
            row.addArrangedSubview(caption)
            let space = NSView()
            space.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(space)
            row.addArrangedSubview(control)
            style.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: style.widthAnchor).isActive = true
        }
        let styleGroup = group("标注样式", content: style)
        settings.addArrangedSubview(styleGroup)
        let help = NSTextField(wrappingLabelWithString: "选择后拖动移动 · 双击编辑文字\nDelete 删除标注\nEsc 取消操作 / 关闭窗口")
        help.font = .systemFont(ofSize: 11)
        help.textColor = .secondaryLabelColor
        help.maximumNumberOfLines = 0
        settings.addArrangedSubview(help)
        for view in [heading, toolGroup, styleGroup, help] {
            view.widthAnchor.constraint(equalTo: settings.widthAnchor, constant: -36).isActive = true
        }

        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = NSColor(calibratedWhite: 0.15, alpha: 1)
        scrollView.documentView = canvas
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 12
        scrollView.layer?.masksToBounds = true

        let zoom = horizontalStack(spacing: 6)
        let zoomCaption = NSTextField(labelWithString: "画布缩放")
        zoomCaption.font = .systemFont(ofSize: 11)
        zoomCaption.textColor = .secondaryLabelColor
        zoom.addArrangedSubview(zoomCaption)
        let zoomOut = button("−", action: #selector(zoomOut(_:)))
        zoomOut.toolTip = "缩小"
        zoom.addArrangedSubview(zoomOut)
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        zoomLabel.alignment = .center
        zoomLabel.widthAnchor.constraint(equalToConstant: 54).isActive = true
        zoom.addArrangedSubview(zoomLabel)
        let zoomIn = button("+", action: #selector(zoomIn(_:)))
        zoomIn.toolTip = "放大"
        zoom.addArrangedSubview(zoomIn)
        zoom.addArrangedSubview(button("适配", action: #selector(fitImage(_:))))
        zoom.addArrangedSubview(button("100%", action: #selector(actualSize(_:))))

        let toolbarDivider = NSBox()
        toolbarDivider.boxType = .separator
        let sidebarDivider = NSBox()
        sidebarDivider.boxType = .separator
        for view in [toolbar, toolbarDivider, sidebar, sidebarDivider, scrollView, zoom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            toolbar.heightAnchor.constraint(equalToConstant: 36),
            toolbarDivider.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 14),
            toolbarDivider.heightAnchor.constraint(equalToConstant: 1),
            toolbarDivider.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbarDivider.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            sidebar.topAnchor.constraint(equalTo: toolbarDivider.bottomAnchor),
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 252),
            sidebarDivider.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            sidebarDivider.widthAnchor.constraint(equalToConstant: 1),
            sidebarDivider.topAnchor.constraint(equalTo: sidebar.topAnchor),
            sidebarDivider.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor),
            scrollView.topAnchor.constraint(equalTo: toolbarDivider.bottomAnchor, constant: 20),
            scrollView.leadingAnchor.constraint(equalTo: sidebarDivider.trailingAnchor, constant: 20),
            scrollView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            zoom.topAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: 12),
            zoom.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            zoom.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor),
            zoom.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14)
        ])
    }

    private func horizontalStack(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    private func styleButton(_ button: NSButton, symbol: String) {
        button.bezelStyle = .rounded
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
    }

    private func group(_ title: String, content: NSView) -> NSBox {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [label, content])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        let box = NSBox()
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.fillColor = .controlBackgroundColor
        box.borderColor = .separatorColor.withAlphaComponent(0.35)
        box.borderWidth = 1
        box.cornerRadius = 14
        box.contentViewMargins = NSSize(width: 14, height: 16)
        guard let container = box.contentView else { return box }
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            content.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        return box
    }

    private func button(_ title: String, action: Selector) -> NSButton {
        let control = NSButton(title: title, target: self, action: action)
        control.bezelStyle = .rounded
        control.font = .systemFont(ofSize: 12, weight: .medium)
        return control
    }

    @objc private func selectTool(_ sender: NSButton) {
        canvas?.tool = AnnotationTool.allCases[sender.tag]
        for button in toolButtons {
            button.state = button === sender ? .on : .off
            button.contentTintColor = button === sender ? SnapTheme.accentNS : .labelColor
        }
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

/// Keeps the first settings group at the top when the window is short enough to scroll.
private final class AnnotationSidebarStackView: NSStackView {
    override var isFlipped: Bool { true }
}
