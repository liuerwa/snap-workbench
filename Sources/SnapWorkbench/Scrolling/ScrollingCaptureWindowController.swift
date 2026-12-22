import AppKit
import UniformTypeIdentifiers

private final class ScrollingFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class ScrollingFlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class ScrollingImageDropView: NSView {
    var onFiles: (([URL]) -> Void)?
    var acceptsFiles: (() -> Bool)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        acceptsFiles?() == true && !files(sender).isEmpty ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard acceptsFiles?() == true else { return false }
        let urls = files(sender)
        guard !urls.isEmpty else { return false }
        onFiles?(urls)
        return true
    }

    private func files(_ sender: NSDraggingInfo) -> [URL] {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }
}

/// Call present() (or showWindow(nil)) after region selection, or use init(onComplete:) for files only.
/// The panel never activates the app. region uses AppKit global screen coordinates in points;
/// matching/cropping uses image pixels. File-only mode has no screen capture dependency.
@MainActor
final class ScrollingCaptureWindowController: NSWindowController, NSWindowDelegate {
    typealias Capture = @MainActor (CGRect?) async throws -> NSImage

    private let region: CGRect?
    private let onComplete: (NSImage) -> Void
    private let capture: Capture?
    private var isManualMode: Bool { region == nil }
    private let engine = ScrollingCaptureEngine()
    private var workTask: Task<Void, Never>?
    private var jobID = UUID()
    private var isWorking = false
    private var isRunning = false
    private var isExporting = false
    private var isPausable = false
    private var isClosed = false
    private var didComplete = false
    private var snapshot: ScrollingSessionSnapshot?
    private var importQueue: [URL] = []

    private let statusLabel = NSTextField(wrappingLabelWithString: "点击“开始滚动”，等待 2 秒后在目标窗口向下滚动。浮动面板不会抢走焦点。")
    private let dimensionsLabel = NSTextField(labelWithString: "尚未接入图片")
    private let queueLabel = NSTextField(wrappingLabelWithString: "也可选择或拖入多张图片；按文件名自然排序，分批添加可指定顺序。")
    private let lastPreview = NSImageView()
    private let pendingPreview = NSImageView()
    private let startButton = NSButton(title: "开始滚动", target: nil, action: nil)
    private let pauseButton = NSButton(title: "暂停", target: nil, action: nil)
    private let finishButton = NSButton(title: "停止并完成", target: nil, action: nil)
    private let undoButton = NSButton(title: "撤销末帧", target: nil, action: nil)
    private let grabButton = NSButton(title: "手动抓取", target: nil, action: nil)
    private let selectButton = NSButton(title: "选择图片…", target: nil, action: nil)
    private let skipQueuedButton = NSButton(title: "跳过排队首张", target: nil, action: nil)
    private let applyButton = NSButton(title: "按此重叠接入", target: nil, action: nil)
    private let discardButton = NSButton(title: "丢弃待接入帧", target: nil, action: nil)
    private let automatic = NSButton(checkboxWithTitle: "自动向下滚动（移出选区暂停）", target: nil, action: nil)
    private let intervalPopup = NSPopUpButton()
    private let overlapSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let headerSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let footerSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let overlapLabel = NSTextField(labelWithString: "内容重叠：0 px")
    private let headerLabel = NSTextField(labelWithString: "固定头部：0 px")
    private let footerLabel = NSTextField(labelWithString: "固定尾部：0 px")

    convenience init(region: CGRect, onComplete: @escaping (NSImage) -> Void) {
        self.init(region: region, onComplete: onComplete, capture: { region in
            try await ScreenCaptureService.capture(region: region)
        })
    }

    /// File-only entry point: never installs or invokes ScreenCaptureService, even without permission.
    convenience init(onComplete: @escaping (NSImage) -> Void) {
        self.init(captureRegion: nil, onComplete: onComplete, capture: nil)
    }

    /// Injectable capture for callers/tests that must not access screen recording permissions.
    convenience init(region: CGRect, onComplete: @escaping (NSImage) -> Void, capture: @escaping Capture) {
        self.init(captureRegion: region, onComplete: onComplete, capture: capture)
    }

    private init(captureRegion: CGRect?, onComplete: @escaping (NSImage) -> Void, capture: Capture?) {
        self.region = captureRegion
        self.onComplete = onComplete
        self.capture = capture
        let panel = ScrollingFloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 570, height: 700),
                                           styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel],
                                           backing: .buffered, defer: false)
        panel.title = captureRegion == nil ? "图片手动拼接" : "滚动长截图 · 手动拼接"
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        super.init(window: panel)
        panel.delegate = self
        if isManualMode {
            statusLabel.stringValue = "手动拼接：选择或拖入多张图片，自动检测重叠；不确定时可手动调整，再完成输出。无需屏幕录制权限。"
            pauseButton.title = "暂停导入"
            finishButton.title = "完成拼接"
        }
        buildInterface(in: panel)
        placePanel(panel)
        refreshControls()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func present() { showWindow(nil) }

    override func showWindow(_ sender: Any?) {
        guard !isClosed else { return }
        window?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        isClosed = true
        cancelWork()
        importQueue.removeAll()
        lastPreview.image = nil
        pendingPreview.image = nil
        let engine = engine
        Task { await engine.reset() }
    }

    private func buildInterface(in panel: NSPanel) {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        guard let content = panel.contentView else { return }
        let scroll = NSScrollView(frame: content.bounds)
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        content.addSubview(scroll)
        let document = ScrollingFlippedView(frame: NSRect(x: 0, y: 0, width: 570, height: 700))
        scroll.documentView = document
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -16),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 14),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: document.bottomAnchor, constant: -14)
        ])
        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.maximumNumberOfLines = 4
        dimensionsLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        stack.addArrangedSubview(statusLabel)
        stack.addArrangedSubview(dimensionsLabel)

        configure(startButton, action: #selector(start))
        configure(pauseButton, action: #selector(pause))
        configure(finishButton, action: #selector(finish))
        configure(undoButton, action: #selector(undo))
        configure(grabButton, action: #selector(grab))
        configure(selectButton, action: #selector(selectImages))
        configure(skipQueuedButton, action: #selector(skipQueued))
        configure(applyButton, action: #selector(applyManual))
        configure(discardButton, action: #selector(discardPending))
        if isManualMode {
            stack.addArrangedSubview(row([startButton, pauseButton, finishButton, undoButton]))
        } else {
            stack.addArrangedSubview(row([startButton, pauseButton, finishButton, automatic]))
            intervalPopup.addItems(withTitles: ["0.8 秒", "1.2 秒", "2 秒"])
            intervalPopup.selectItem(at: 1)
            stack.addArrangedSubview(row([grabButton, undoButton, NSTextField(labelWithString: "采样间隔"), intervalPopup]))
        }

        let drop = ScrollingImageDropView(frame: .zero)
        drop.translatesAutoresizingMaskIntoConstraints = false
        drop.heightAnchor.constraint(equalToConstant: 66).isActive = true
        drop.onFiles = { [weak self] urls in self?.enqueue(urls) }
        drop.acceptsFiles = { [weak self] in self.map { !$0.isWorking && !$0.isClosed } ?? false }
        let dropLabel = NSTextField(labelWithString: "拖入图片到这里，或")
        let dropRow = row([dropLabel, selectButton])
        dropRow.translatesAutoresizingMaskIntoConstraints = false
        drop.addSubview(dropRow)
        NSLayoutConstraint.activate([
            dropRow.centerXAnchor.constraint(equalTo: drop.centerXAnchor),
            dropRow.centerYAnchor.constraint(equalTo: drop.centerYAnchor)
        ])
        stack.addArrangedSubview(drop)
        queueLabel.font = .systemFont(ofSize: 11)
        queueLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(queueLabel)
        stack.addArrangedSubview(row([skipQueuedButton]))

        for image in [lastPreview, pendingPreview] {
            image.imageScaling = .scaleProportionallyUpOrDown
            image.wantsLayer = true
            image.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            image.widthAnchor.constraint(equalToConstant: 250).isActive = true
            image.heightAnchor.constraint(equalToConstant: 140).isActive = true
        }
        let previews = row([previewColumn("已接入末帧", lastPreview), previewColumn("待接入帧", pendingPreview)])
        previews.distribution = .fillEqually
        stack.addArrangedSubview(previews)
        let hint = NSTextField(wrappingLabelWithString: "自动匹配失败会暂停。对照预览调整下列像素数后接入；0 重叠表示直接相接。固定头尾从每次接入的接缝处去重，内容重叠不含头尾。")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        stack.addArrangedSubview(hint)
        for (slider, label) in [(overlapSlider, overlapLabel), (headerSlider, headerLabel), (footerSlider, footerLabel)] {
            slider.target = self
            slider.action = #selector(sliderChanged)
            slider.isContinuous = true
            label.widthAnchor.constraint(equalToConstant: 155).isActive = true
            slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
            stack.addArrangedSubview(row([label, slider]))
        }
        stack.addArrangedSubview(row([applyButton, discardButton]))
        let limitText = "限制：单帧 1200 万像素，原始帧合计 96 MiB；最多 200 帧、6 万像素高、2400 万输出像素。"
        let limits = NSTextField(wrappingLabelWithString: limitText + (isManualMode
            ? "图片像素宽度须一致；重复列表或低细节画面需手动确认。"
            : "仅自动识别向下滚动；重复列表或低细节画面需手动确认。"))
        limits.font = .systemFont(ofSize: 11)
        limits.textColor = .secondaryLabelColor
        stack.addArrangedSubview(limits)
        for view in stack.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        // Size to the actual content instead of clipping text on different system fonts.
        stack.layoutSubtreeIfNeeded()
        let fullHeight = max(680, stack.fittingSize.height + 28)
        document.setFrameSize(NSSize(width: 570, height: fullHeight))
        let screen = targetScreen
        let availableHeight = max(300, (screen?.visibleFrame.height ?? 850) - 50)
        panel.setContentSize(NSSize(width: 570, height: min(fullHeight, availableHeight)))
        document.scroll(.zero)
    }

    private func configure(_ button: NSButton, action: Selector) { button.target = self; button.action = action }

    private func row(_ views: [NSView]) -> NSStackView {
        let result = NSStackView(views: views)
        result.orientation = .horizontal
        result.alignment = .centerY
        result.spacing = 8
        return result
    }

    private func previewColumn(_ title: String, _ image: NSImageView) -> NSStackView {
        let result = NSStackView(views: [NSTextField(labelWithString: title), image])
        result.orientation = .vertical
        result.spacing = 4
        return result
    }

    private var targetScreen: NSScreen? {
        region.flatMap { rect in NSScreen.screens.first { $0.frame.intersects(rect) } } ?? NSScreen.main
    }

    private func placePanel(_ panel: NSPanel) {
        guard let region else { panel.center(); return }
        let screen = targetScreen
        guard let visible = screen?.visibleFrame else { panel.center(); return }
        let x = min(max(region.maxX + 12, visible.minX), max(visible.minX, visible.maxX - panel.frame.width))
        let y = min(max(region.maxY - panel.frame.height, visible.minY), max(visible.minY, visible.maxY - panel.frame.height))
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    @objc private func start() {
        guard !isWorking, snapshot?.pendingHeight ?? 0 == 0 else { return }
        if !importQueue.isEmpty { importNextFiles(); return }
        guard !isManualMode else { return }
        guard validRegion else { report("截图区域无效，请重新选择区域；也可使用手动图片拼接。", failure: true); return }
        let auto = automatic.state == .on
        if auto && !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
            report("自动滚动需要辅助功能权限。请授权后重试，或取消勾选使用手动滚动。", failure: true)
            return
        }
        let id = beginWork(running: true)
        report(auto ? "请在 2 秒内将光标移到选区内，移出即可暂停。" : "2 秒后开始采样，请在目标窗口缓慢向下滚动。")
        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                var target: Int?
                var duplicates = 0
                while !Task.isCancelled, self.jobID == id, !self.isClosed {
                    let previousCount = self.snapshot?.count ?? 0
                    let shouldContinue = try await self.captureFrame(id: id)
                    guard shouldContinue else { break }
                    if auto, let region = self.region {
                        duplicates = previousCount == self.snapshot?.count ? duplicates + 1 : 0
                        if duplicates >= 2 { self.report("画面不再变化，已暂停，可完成长截图。"); break }
                        let mouse = NSEvent.mouseLocation
                        let window = NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0)
                        guard region.contains(mouse), window > 0, window != self.window?.windowNumber,
                              target == nil || target == window, CGPreflightPostEventAccess(),
                              let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                                  wheel1: -Int32(max(1, min(600, region.height * 0.46))), wheel2: 0, wheel3: 0) else {
                            self.report("光标离开选区、目标窗口变化或权限不可用，已暂停。"); break
                        }
                        target = window
                        wheel.location = CGPoint(x: mouse.x, y: NSScreen.screens[0].frame.maxY - mouse.y)
                        wheel.post(tap: .cghidEventTap)
                    }
                    let seconds = [0.8, 1.2, 2.0][max(0, self.intervalPopup.indexOfSelectedItem)]
                    try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                }
            } catch is CancellationError {
                // Pause/close owns the status message.
            } catch { self.reportError(error, id: id) }
            self.endWork(id)
        }
    }

    @objc private func pause() {
        guard isWorking, isPausable, !isExporting else { return }
        cancelWork()
        report(isManualMode ? "导入已暂停，可继续导入、撤销或完成拼接。" : "已暂停。可继续向下滚动后恢复采样，或手动抓取、撤销、完成。")
    }

    @objc private func grab() {
        guard !isManualMode else { return }
        guard !isWorking, snapshot?.pendingHeight ?? 0 == 0, importQueue.isEmpty else { return }
        guard validRegion else { report("截图区域无效，请重新选择区域。", failure: true); return }
        let id = beginWork(pausable: true)
        report("正在手动抓取…")
        workTask = Task { [weak self] in
            guard let self else { return }
            do { _ = try await self.captureFrame(id: id) }
            catch is CancellationError { }
            catch { self.reportError(error, id: id) }
            self.endWork(id)
        }
    }

    private func captureFrame(id: UUID) async throws -> Bool {
        guard let capture, let region else { return false }
        let image = try await capture(region)
        try Task.checkCancellation()
        guard let cgImage = image.bitmapCGImage else { throw ScrollingStitchError.invalidImage }
        let result = try await engine.append(cgImage: cgImage)
        try Task.checkCancellation()
        await updateSnapshot(id: id)
        guard id == jobID, !isClosed else { return false }
        return show(result, context: "采样")
    }

    @objc private func selectImages() {
        guard !isWorking, !isClosed else { return }
        let picker = NSOpenPanel()
        picker.title = "选择要拼接的图片（按文件名排序）"
        picker.allowedContentTypes = [.image]
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.begin { [weak self] response in
            guard response == .OK else { return }
            Task { @MainActor in self?.enqueue(picker.urls) }
        }
    }

    private func enqueue(_ urls: [URL]) {
        guard !isWorking, !isClosed else { return }
        guard urls.count + importQueue.count + (snapshot?.count ?? 0) <= 200 else {
            report("每组最多 200 张图片，请分组拼接。", failure: true); return
        }
        importQueue += urls.filter(\.isFileURL).sorted {
            let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
        }
        updateQueueLabel()
        if snapshot?.pendingHeight ?? 0 > 0 {
            report("图片已排队，请先处理待接入帧。")
            refreshControls()
        } else { importNextFiles() }
    }

    @objc private func skipQueued() {
        guard !isWorking, !importQueue.isEmpty else { return }
        let skipped = importQueue.removeFirst()
        updateQueueLabel()
        report("已跳过 \(skipped.lastPathComponent)。")
        refreshControls()
        if (snapshot?.pendingHeight ?? 0) == 0 { importNextFiles() }
    }

    private func importNextFiles() {
        guard !isWorking, !importQueue.isEmpty else { return }
        let id = beginWork(pausable: true)
        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                while !self.importQueue.isEmpty, !Task.isCancelled {
                    let url = self.importQueue[0]
                    self.report("正在读取 \(url.lastPathComponent)…")
                    let result = try await self.engine.append(url: url)
                    guard self.jobID == id, !self.isClosed else { break }
                    self.importQueue.removeFirst()
                    self.updateQueueLabel()
                    try Task.checkCancellation()
                    await self.updateSnapshot(id: id)
                    guard self.jobID == id, !self.isClosed else { break }
                    if !self.show(result, context: url.lastPathComponent) { break }
                }
            } catch is CancellationError { }
            catch { self.reportError(error, id: id) }
            self.endWork(id)
        }
    }

    @objc private func sliderChanged() {
        let bound = max(0, min(snapshot?.lastHeight ?? 0, snapshot?.pendingHeight ?? 0) - 1)
        headerSlider.integerValue = min(bound, headerSlider.integerValue)
        footerSlider.maxValue = Double(max(0, bound - headerSlider.integerValue))
        footerSlider.integerValue = min(Int(footerSlider.maxValue), footerSlider.integerValue)
        overlapSlider.maxValue = Double(max(0, bound - headerSlider.integerValue - footerSlider.integerValue))
        overlapSlider.integerValue = min(Int(overlapSlider.maxValue), overlapSlider.integerValue)
        overlapLabel.stringValue = "内容重叠：\(overlapSlider.integerValue) px"
        headerLabel.stringValue = "固定头部：\(headerSlider.integerValue) px"
        footerLabel.stringValue = "固定尾部：\(footerSlider.integerValue) px"
    }

    @objc private func applyManual() {
        guard !isWorking, snapshot?.pendingHeight ?? 0 > 0 else { return }
        let overlap = overlapSlider.integerValue, header = headerSlider.integerValue, footer = footerSlider.integerValue
        let id = beginWork()
        workTask = Task { [weak self] in
            guard let self else { return }
            var accepted = false
            do {
                try await self.engine.applyManual(overlap: overlap, header: header, footer: footer)
                await self.updateSnapshot(id: id)
                if self.jobID == id { self.report("已按手动设置接入，内容重叠 \(overlap) px；可撤销末帧。") }
                accepted = true
            } catch { self.reportError(error, id: id) }
            self.endWork(id)
            if accepted, !self.isClosed { self.importNextFiles() }
        }
    }

    @objc private func discardPending() {
        guard !isWorking else { return }
        let id = beginWork()
        workTask = Task { [weak self] in
            guard let self else { return }
            await self.engine.discardPending()
            await self.updateSnapshot(id: id)
            if self.jobID == id { self.report("已丢弃待接入帧。") }
            self.endWork(id)
            if !self.isClosed { self.importNextFiles() }
        }
    }

    @objc private func undo() {
        guard !isWorking else { return }
        let id = beginWork()
        workTask = Task { [weak self] in
            guard let self else { return }
            await self.engine.undo()
            await self.updateSnapshot(id: id)
            if self.jobID == id { self.report("已撤销末帧，并清除尚未接入的候选帧。") }
            self.endWork(id)
        }
    }

    @objc private func finish() {
        guard !isExporting, (snapshot?.count ?? 0) > 0 else { return }
        cancelWork()
        let id = beginWork()
        isExporting = true
        refreshControls()
        report("正在生成已接入图片的长图。待接入帧及排队文件不包含在结果中。")
        workTask = Task { [weak self] in
            guard let self else { return }
            do {
                let pixels = try await self.engine.render()
                try Task.checkCancellation()
                guard self.jobID == id, !self.isClosed, !self.didComplete else { return }
                let image = try ScrollingImageCodec.image(from: pixels)
                self.didComplete = true
                self.onComplete(image)
                self.close()
            } catch is CancellationError { }
            catch { self.reportError(error, id: id) }
            self.endWork(id)
        }
    }

    private var validRegion: Bool {
        guard let region else { return false }
        return [region.origin.x, region.origin.y, region.width, region.height].allSatisfy(\.isFinite)
            && region.width > 0 && region.height > 0
    }

    private func beginWork(running: Bool = false, pausable: Bool = false) -> UUID {
        jobID = UUID()
        isWorking = true
        isRunning = running
        isPausable = running || pausable
        refreshControls()
        return jobID
    }

    private func cancelWork() {
        workTask?.cancel()
        workTask = nil
        jobID = UUID()
        isWorking = false
        isRunning = false
        isExporting = false
        isPausable = false
        refreshControls()
        if !isClosed {
            let id = jobID
            Task { [weak self] in await self?.updateSnapshot(id: id) }
        }
    }

    private func endWork(_ id: UUID) {
        guard id == jobID else { return }
        workTask = nil
        isWorking = false
        isRunning = false
        isExporting = false
        isPausable = false
        refreshControls()
    }

    private func updateSnapshot(id: UUID) async {
        let value = await engine.snapshot()
        guard id == jobID, !isClosed else { return }
        let hadPending = (snapshot?.pendingHeight ?? 0) > 0
        snapshot = value
        lastPreview.image = value.lastPreview.flatMap { try? ScrollingImageCodec.image(from: $0) }
        pendingPreview.image = value.pendingPreview.flatMap { try? ScrollingImageCodec.image(from: $0) }
        dimensionsLabel.stringValue = "\(value.count) 帧 · \(value.width) × \(value.height) px · 原始帧 \(value.bytes / 1_024 / 1_024) MiB"
        if !hadPending, value.pendingHeight > 0 {
            headerSlider.doubleValue = 0
            footerSlider.doubleValue = 0
            headerSlider.maxValue = Double(max(0, min(value.lastHeight, value.pendingHeight) - 1))
            footerSlider.maxValue = headerSlider.maxValue
            overlapSlider.maxValue = headerSlider.maxValue
            overlapSlider.integerValue = min(value.lastHeight, value.pendingHeight) / 2
        }
        sliderChanged()
        refreshControls()
    }

    private func show(_ result: ScrollingStitcher.AppendResult, context: String) -> Bool {
        switch result {
        case .added:
            if let alignment = snapshot?.alignment {
                report("\(context)：已接入。内容重叠 \(alignment.overlap) px，固定头/尾 \(alignment.header)/\(alignment.footer) px。" + (isRunning ? "继续向下滚动；遇到不确定匹配会自动暂停。" : ""))
            } else { report("\(context)：首帧已接入。" + (isRunning ? "请继续向下滚动。" : "")) }
            return true
        case .duplicate:
            report("\(context)：重复帧已跳过，未增加高度。" + (isRunning ? "等待下一次采样。" : ""))
            return true
        case .needsManual(let reason):
            report(reason.rawValue + " 已保留待接入帧；调整下方像素数后接入，或丢弃重抓。", failure: true)
            return false
        }
    }

    private func updateQueueLabel() {
        queueLabel.stringValue = importQueue.isEmpty
            ? "选择或拖入多张图片；按文件名自然排序，分批添加可指定顺序。"
            : "还有 \(importQueue.count) 张排队；下一张：\(importQueue[0].lastPathComponent)"
    }

    private func refreshControls() {
        let pending = (snapshot?.pendingHeight ?? 0) > 0
        startButton.title = isManualMode || !importQueue.isEmpty ? "继续导入" : "开始滚动"
        startButton.isHidden = isManualMode && importQueue.isEmpty
        startButton.isEnabled = !isClosed && !isWorking && !pending && (!isManualMode || !importQueue.isEmpty)
        pauseButton.isEnabled = isWorking && isPausable && !isExporting
        finishButton.isEnabled = !isClosed && !isExporting && (snapshot?.count ?? 0) > 0
        undoButton.isEnabled = !isClosed && !isWorking && (snapshot?.count ?? 0) > 0
        grabButton.isHidden = isManualMode
        grabButton.isEnabled = !isManualMode && !isClosed && !isWorking && !pending && importQueue.isEmpty
        selectButton.isEnabled = !isClosed && !isWorking
        skipQueuedButton.isEnabled = !isClosed && !isWorking && !importQueue.isEmpty
        applyButton.isEnabled = !isClosed && !isWorking && pending
        discardButton.isEnabled = !isClosed && !isWorking && pending
        automatic.isEnabled = !isWorking && !isClosed
        intervalPopup.isHidden = isManualMode
        intervalPopup.isEnabled = !isManualMode && !isWorking
        for slider in [overlapSlider, headerSlider, footerSlider] { slider.isEnabled = !isWorking && pending && !isClosed }
    }

    private func report(_ message: String, failure: Bool = false) {
        guard !isClosed else { return }
        statusLabel.stringValue = message
        statusLabel.textColor = failure ? .systemOrange : .labelColor
        statusLabel.toolTip = message
    }

    private func reportError(_ error: Error, id: UUID) {
        guard id == jobID, !isClosed else { return }
        report("操作已暂停：\(error.localizedDescription) 可重试或完成已接入图片。", failure: true)
    }
}
