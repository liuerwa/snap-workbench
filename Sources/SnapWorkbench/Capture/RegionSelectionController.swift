import AppKit
import SwiftUI

@MainActor
final class RegionSelectionController {
    enum Mode { case standard, demo, preset, quick, scrolling, ocr, translate, framed }
    struct Result {
        let region: CGRect
        let image: NSImage
        let output: CaptureOutput
    }
    var onMultiple: (([CGWindowID], NSScreen, CGRect) -> Void)?
    private var panels: [NSPanel] = []
    private var completion: ((Result?) -> Void)?
    private var eventMonitor: Any?

    func select(mode: Mode, completion: @escaping (Result?) -> Void) async throws {
        var snapshots: [(NSScreen, NSImage)] = []
        var windows: [CGRect] = []
        var windowIDs: [CGWindowID] = []
        if mode == .demo {
            let screen = NSScreen.underMouse
            let sample = AppCoordinator.demoImage()
            let rect = CGRect(x: (screen.frame.width - sample.size.width) / 2, y: (screen.frame.height - sample.size.height) / 2,
                              width: sample.size.width, height: sample.size.height)
            let backdrop = NSImage(size: screen.frame.size)
            backdrop.lockFocus()
            NSColor(white: 0.23, alpha: 1).setFill(); CGRect(origin: .zero, size: screen.frame.size).fill()
            sample.draw(in: rect); backdrop.unlockFocus()
            snapshots.append((screen, backdrop))
            windows = [CGRect(x: screen.frame.minX + rect.minX, y: NSScreen.screens[0].frame.maxY - screen.frame.minY - rect.maxY, width: rect.width, height: rect.height)]
        } else {
            for screen in NSScreen.screens {
                snapshots.append((screen, try await ScreenCaptureService.capture(region: screen.frame, includeCursor: mode == .scrolling ? false : nil)))
            }
            let visible = ScreenCaptureService.visibleWindows()
            windows = visible.map(\.frame); windowIDs = visible.map(\.id)
        }
        guard !snapshots.isEmpty else { throw AppError.message("没有可用的屏幕。") }
        self.completion = completion
        NSApp.activate(ignoringOtherApps: true)
        let current = NSScreen.underMouse
        for (screen, image) in snapshots {
            let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = true
            panel.hasShadow = false
            panel.acceptsMouseMovedEvents = true
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size), image: image,
                                     windows: CaptureGeometry.localWindows(windows, screen: screen.frame, primaryTop: NSScreen.screens[0].frame.maxY), mode: mode)
            if mode == .standard {
                let ids = zip(windows, windowIDs).compactMap { frame, id in
                    CaptureGeometry.localWindows([frame], screen: screen.frame, primaryTop: NSScreen.screens[0].frame.maxY).isEmpty ? nil : id
                }
                view.onMultiple = { [weak self] indices, rect in
                    self?.finish(nil)
                    self?.onMultiple?(indices.map { ids[$0] }, screen, rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY))
                }
            }
            view.onActivate = { [weak self, weak view] in
                guard let self, let view else { return }
                for panel in panels {
                    if let other = panel.contentView as? SelectionView, other !== view { other.deactivate() }
                }
            }
            view.onFinish = { [weak self] result in
                self?.finish(result.map { Result(region: $0.region.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY),
                                                image: $0.image, output: $0.output) })
            }
            panel.contentView = view
            panels.append(panel)
            panel.orderFrontRegardless()
        }
        if let panel = panels.first(where: { $0.frame == current.frame }) ?? panels.first,
           let view = panel.contentView as? SelectionView {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
            view.begin(at: panel.mouseLocationOutsideOfEventStream)
        }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self, let overlay = event.window?.contentView as? SelectionView else { return event }
            guard panels.contains(where: { $0 === event.window }) else { return event }
            if event.type == .flagsChanged { overlay.modifierChanged(event); return event }
            return overlay.handleKey(event) ? nil : event
        }
    }
    func cancel() { finish(nil) }
    private func finish(_ result: Result?) {
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }; eventMonitor = nil
        panels.forEach { $0.orderOut(nil) }; panels.removeAll()
        let callback = completion; completion = nil; callback?(result)
    }
}

private final class SelectionPanel: NSPanel { override var canBecomeKey: Bool { true } }

@MainActor
final class SelectionView: NSView, NSTextFieldDelegate {
    typealias Result = RegionSelectionController.Result
    let image: NSImage
    private let bitmap: CGImage?
    private let windows: [CGRect]
    private let mode: RegionSelectionController.Mode
    private let tools = CaptureTools()
    private let crosshair = UserDefaults.standard.object(forKey: "captureCrosshair") as? Bool ?? true
    private let showHints = !UserDefaults.standard.bool(forKey: "hideCaptureHints")
    private let detectWindows = UserDefaults.standard.object(forKey: "detectWindows") as? Bool ?? true
    private let accent = NSColor(calibratedRed: 0.06, green: 0.67, blue: 1, alpha: 1)
    private var pointer: CGPoint?
    private var hover: CGRect = .zero
    private var drag: (start: CGPoint, original: CGRect, handle: SelectionHandle?)?
    private(set) var selection: CGRect = .zero
    private(set) var canvas: AnnotationCanvasView?
    private var toolbar: NSHostingView<CaptureToolbar>?
    private var textEntry: (field: NSTextField, annotation: Annotation)?
    private var chosen = IndexSet()
    var onMultiple: ((IndexSet, CGRect) -> Void)?
    var onActivate: (() -> Void)?
    var onFinish: ((Result?) -> Void)?

    init(frame: CGRect, image: NSImage, windows: [CGRect], mode: RegionSelectionController.Mode) {
        self.image = image
        bitmap = image.bitmapCGImage
        self.windows = windows
        self.mode = mode
        tools.canScroll = mode != .demo
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self))
        tools.select = { [weak self] in self?.selectTool($0) }
        tools.finish = { [weak self] in self?.finish($0) }
        tools.step = { [weak self] redo in self?.step(redo) }
        tools.changeStyle = { [weak self] style in
            self?.tools.style = style
            self?.canvas?.updateSelectedStyle { $0 = style }
        }
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    func begin(at point: CGPoint) {
        updatePointer(point)
        if mode == .preset {
            let defaults = UserDefaults.standard
            let width = min(bounds.width, max(2, CGFloat(defaults.object(forKey: "presetWidth") as? Int ?? 400)))
            let height = min(bounds.height, max(2, CGFloat(defaults.object(forKey: "presetHeight") as? Int ?? 300)))
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            selection = SelectionHandle.move.adjust(rect, dx: (point.x - width / 2).rounded(), dy: (point.y - height / 2).rounded(), in: bounds)
            onActivate?()
            installCanvas(from: .zero)
        }
    }
    func deactivate() {
        pointer = nil; hover = .zero
        // Never silently discard edits when the user switches displays.
        needsDisplay = true
    }
    private func crop() -> NSImage? {
        guard let bitmap, let crop = bitmap.cropping(to: pixelRect(selection)) else { return nil }
        return NSImage(cgImage: crop, size: selection.size)
    }
    private func pixelRect(_ rect: CGRect) -> CGRect {
        guard let bitmap else { return .zero }
        return CaptureGeometry.pixelRect(region: rect, screen: bounds, pixelSize: CGSize(width: bitmap.width, height: bitmap.height))
    }
    private func installCanvas(from old: CGRect) {
        guard let crop = crop() else { finish(nil); return }
        do {
            let document = try canvas?.document.recropped(to: crop, from: old, to: selection) ?? AnnotationDocument(image: crop)
            canvas?.removeFromSuperview()
            let view = AnnotationCanvasView(document: document)
            canvas = view
            view.frame = selection
            view.style = tools.style
            if tools.tool != .select { view.tool = tools.tool }
            view.onTextRequest = { [weak self] point, existing in self?.editText(at: point, existing: existing) }
            view.onStyleChange = { [weak self] style in self?.tools.style = style }
            view.onSelectionChange = { [weak self] selected in
                if let selected { self?.tools.style = selected.style }
            }
            view.onExport = { [weak self] action in self?.finish(action == .save ? .save : .copy) }
            view.onError = { _ in NSSound.beep() }
            document.onChange = { [weak self, weak view] in
                guard let view else { return }
                view.refresh(); self?.tools.sync(view.document)
            }
            addSubview(view, positioned: .below, relativeTo: nil)
            tools.sync(document)
            if toolbar == nil {
                let width = min(bounds.width - 16, bounds.width >= CaptureToolbar.fullWidth + 16 ? CaptureToolbar.fullWidth : 420)
                let bar = NSHostingView(rootView: CaptureToolbar(tools: tools, width: width))
                bar.sizingOptions = []
                toolbar = bar
                addSubview(bar)
            }
            positionToolbar()
            window?.makeFirstResponder(view)
            needsDisplay = true
        } catch { NSSound.beep(); finish(nil) }
    }
    private func positionToolbar() {
        guard let toolbar else { return }
        let width = toolbar.rootView.width
        let height: CGFloat = (width < CaptureToolbar.fullWidth ? 69 : 38) + (tools.tool == .select ? 0 : 38)
        var safe = bounds.insetBy(dx: 8, dy: 8)
        if let screen = window?.screen { safe.size.height -= screen.safeAreaInsets.top }
        toolbar.frame = CaptureGeometry.toolbarFrame(selection: selection, size: CGSize(width: width, height: height), bounds: safe)
        toolbar.isHidden = false
    }
    private func selectTool(_ tool: AnnotationTool) {
        commitText()
        tools.tool = tool
        canvas?.clearSelection()
        canvas?.tool = tool
        window?.makeFirstResponder(canvas)
        positionToolbar()
    }
    private func step(_ redo: Bool) {
        commitText()
        guard let canvas else { return }
        canvas.cancelGesture()
        if redo { canvas.document.redo() } else { canvas.document.undo() }
    }
    private func finish(_ output: CaptureOutput?) {
        guard let output else { onFinish?(nil); return }
        commitText()
        guard drag == nil, canvas?.hasDraft != true, !selection.isEmpty else { return }
        guard output != .scrolling || (tools.canScroll && !tools.hasEdits) else { NSSound.beep(); return }
        do {
            guard let image = try (output == .scrolling ? crop() : canvas?.document.renderedImage() ?? crop()) else { NSSound.beep(); return }
            onFinish?(Result(region: selection, image: image, output: output))
        } catch { NSSound.beep() }
    }
    private func editText(at point: CGPoint, existing: Annotation?) {
        commitText()
        let item = existing ?? Annotation(tool: .text, start: point, style: tools.style)
        let field = NSTextField(string: item.text)
        field.font = .systemFont(ofSize: item.style.fontSize, weight: .semibold)
        field.textColor = item.style.color
        field.placeholderString = "输入文字"
        field.isEditable = true
        field.isSelectable = true
        field.isBezeled = true
        field.focusRingType = .none
        field.delegate = self
        let h = item.style.fontSize + 12, w = min(320, bounds.width - 12)
        field.frame = CGRect(x: max(4, min(selection.minX + point.x - 3, bounds.width - w - 4)),
                             y: max(4, selection.maxY - point.y - h + 4), width: w, height: h)
        textEntry = (field, item)
        addSubview(field)
        // Let the canvas finish processing mouseDown before transferring the field editor.
        DispatchQueue.main.async { [weak self, weak field] in
            guard let field, self?.textEntry?.field === field else { return }
            field.selectText(nil)
        }
    }
    func controlTextDidEndEditing(_ obj: Notification) { commitText() }
    private func commitText(cancel: Bool = false) {
        guard var entry = textEntry, let canvas else { return }
        textEntry = nil
        entry.field.delegate = nil
        let value = entry.field.currentEditor()?.string ?? entry.field.stringValue
        entry.field.removeFromSuperview()
        if window?.firstResponder == nil { window?.makeFirstResponder(canvas) }
        guard !cancel, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        entry.annotation.text = value
        if canvas.document.annotations.contains(where: { $0.id == entry.annotation.id }) { canvas.document.replace(entry.annotation) }
        else { canvas.document.add(entry.annotation) }
    }

    private func handle(at point: CGPoint) -> SelectionHandle? {
        SelectionHandle.allCases.first { handle in
            let c = handle.center(in: selection)
            return handle != .move && hypot(c.x - point.x, c.y - point.y) <= 6
        }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard let canvas, hit === canvas else { return hit }
        let p = convert(point, from: superview)
        if handle(at: p) != nil { return self }
        if tools.tool == .select, canvas.document.annotation(at: canvas.convert(p, from: self)) == nil { return self }
        return hit
    }
    private func updatePointer(_ p: CGPoint) {
        pointer = p
        if canvas == nil && drag == nil {
            hover = detectWindows ? windows.first(where: { $0.contains(p) }) ?? .zero : .zero
        }
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) { if drag == nil { deactivate() } }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if canvas == nil {
            if window?.isKeyWindow != true { window?.makeKey() }
            updatePointer(point)
        }
        else if let handle = handle(at: point) {
            (handle == .left || handle == .right ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
        } else if selection.contains(point), tools.tool == .select { NSCursor.openHand.set() }
    }
    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        onActivate?()
        commitText()
        let p = convert(event.locationInWindow, from: nil)
        if canvas == nil, onMultiple != nil, event.modifierFlags.contains(.shift) || !chosen.isEmpty {
            guard let index = windows.firstIndex(where: { $0.contains(p) }) else { NSSound.beep(); return }
            if chosen.contains(index) { chosen.remove(index) } else { chosen.insert(index) }
            needsDisplay = true
            return
        }
        var grip: SelectionHandle?
        if let canvas {
            grip = handle(at: p)
            if grip == nil, selection.contains(p) {
                if event.clickCount == 2 { finish(.doubleClick); return }
                grip = .move
                canvas.clearSelection()
            } else if grip == nil, canvas.document.canUndo || canvas.document.canRedo { NSSound.beep(); return }
        }
        updatePointer(p)
        drag = (p, selection, grip)
        if grip == nil {
            canvas?.removeFromSuperview(); canvas = nil
            toolbar?.isHidden = true
            selection = .zero
            hover = detectWindows ? windows.first(where: { $0.contains(p) }) ?? .zero : .zero
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let p = convert(event.locationInWindow, from: nil)
        let next: CGRect
        if let handle = drag.handle {
            next = handle.adjust(drag.original, dx: (p.x - drag.start.x).rounded(), dy: (p.y - drag.start.y).rounded(), in: bounds)
        } else {
            next = CGRect(x: min(drag.start.x, p.x), y: min(drag.start.y, p.y), width: abs(drag.start.x - p.x), height: abs(drag.start.y - p.y)).integral.intersection(bounds)
        }
        canvas?.isHidden = true; toolbar?.isHidden = true
        selection = next
        updatePointer(p)
    }
    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        self.drag = nil
        if selection.width < 2 || selection.height < 2 {
            let p = convert(event.locationInWindow, from: nil)
            selection = hypot(p.x - drag.start.x, p.y - drag.start.y) < 3 ? hover : .zero
        }
        guard selection.width >= 2, selection.height >= 2 else { selection = .zero; needsDisplay = true; return }
        switch mode {
        case .quick: finish(.copy)
        case .translate: finish(.translate)
        case .ocr: finish(.ocr)
        case .scrolling: finish(.scrolling)
        default:
            if selection == drag.original, let canvas {
                canvas.isHidden = false; toolbar?.isHidden = false; needsDisplay = true
            } else { installCanvas(from: drag.original) }
        }
    }
    override func rightMouseDown(with event: NSEvent) { finish(nil) }
    private var lastOption: TimeInterval?
    func modifierChanged(_ event: NSEvent) {
        guard canvas != nil, textEntry == nil, drag == nil, [58, 61].contains(event.keyCode),
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .option,
              UserDefaults.standard.bool(forKey: "doubleOptionOpen") else { return }
        if let previous = lastOption, event.timestamp - previous < NSEvent.doubleClickInterval {
            lastOption = nil; finish(.open)
        } else { lastOption = event.timestamp }
    }
    func handleKey(_ event: NSEvent) -> Bool {
        lastOption = nil
        if let entry = textEntry {
            if (entry.field.currentEditor() as? NSTextView)?.hasMarkedText() == true { return false }
            if event.keyCode == 53 { commitText(cancel: true); return true }
            if event.keyCode == 36 || event.keyCode == 76 { commitText(); return true }
            return false
        }
        if event.keyCode == 53 { finish(nil); return true }
        let key = event.charactersIgnoringModifiers?.lowercased()
        if !chosen.isEmpty {
            if event.keyCode == 36 || event.keyCode == 76 {
                let union = chosen.reduce(CGRect.null) { $0.union(windows[$1]) }
                onMultiple?(chosen, union)
            }
            return true
        }
        if canvas == nil, let key, ["c", "r", "g"].contains(key), let pointer, let code = sample(at: pointer)?.code {
            let color = key == "r" ? code.rgb : key == "g" ? code.hex : code.custom
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(color, forType: .string); finish(nil); return true
        }
        guard canvas != nil, drag == nil else { return false }
        if canvas?.hasDraft == true { return true }
        if event.modifierFlags.contains(.command) {
            switch key {
            case "c": finish(.copy)
            case "s": finish(.save)
            case "z": step(event.modifierFlags.contains(.shift))
            default: return false
            }
        } else if !event.modifierFlags.intersection([.control, .option]).isEmpty { return false }
        else if event.keyCode == 36 || event.keyCode == 76 { finish(.copy) }
        else if (123...126).contains(event.keyCode) {
            let delta: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            let old = selection
            selection = SelectionHandle.move.adjust(old, dx: event.keyCode == 123 ? -delta : event.keyCode == 124 ? delta : 0,
                                                    dy: event.keyCode == 125 ? -delta : event.keyCode == 126 ? delta : 0, in: bounds)
            if old != selection { installCanvas(from: old) }
        } else {
            switch key {
            case "p": finish(.pin)
            case "l": if #available(macOS 14.4, *) { finish(.translate) } else { NSSound.beep() }
            case "o": finish(.ocr)
            case "e": finish(.editor)
            case "s": finish(.scrolling)
            default:
                guard let key, let tool = AnnotationTool.forKey(key) else { return false }
                selectTool(tool)
            }
        }
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds)
        if !chosen.isEmpty {
            NSColor.black.withAlphaComponent(0.45).setFill(); bounds.fill()
            for index in chosen {
                let rect = windows[index]
                NSGraphicsContext.saveGraphicsState(); NSBezierPath(rect: rect).addClip(); image.draw(in: bounds); NSGraphicsContext.restoreGraphicsState()
                NSColor.systemGreen.setStroke(); let outline = NSBezierPath(rect: rect); outline.lineWidth = 3; outline.stroke()
            }
            drawLabel("已选择 \(chosen.count) 个窗口 · 单击增减 · 回车合成 · Esc 取消", at: CGPoint(x: 18, y: 18))
            return
        }
        let area = selection.isEmpty ? hover : selection
        let mask = NSBezierPath(rect: bounds)
        if !area.isEmpty { mask.appendRect(area) }
        mask.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.38).setFill(); mask.fill()
        if !area.isEmpty {
            accent.setStroke()
            let edge = NSBezierPath(rect: area.insetBy(dx: -0.5, dy: -0.5)); edge.lineWidth = 1; edge.stroke()
            let pixels = pixelRect(area)
            let origin = CGPoint(x: max(6, min(bounds.maxX - 140, area.minX)), y: min(bounds.maxY - 28, area.maxY + 6))
            drawLabel("\(Int(pixels.width)) × \(Int(pixels.height))", at: origin)
            if canvas != nil, drag == nil {
                for grip in SelectionHandle.allCases where grip != .move {
                    let c = grip.center(in: area)
                    let dot = NSBezierPath(ovalIn: CGRect(x: c.x - 4, y: c.y - 4, width: 8, height: 8))
                    NSColor.white.setFill(); dot.fill(); accent.setStroke(); dot.lineWidth = 1.5; dot.stroke()
                }
            }
        }
        if let pointer, canvas == nil || drag != nil {
            if crosshair {
                accent.withAlphaComponent(0.75).setFill()
                CGRect(x: pointer.x, y: 0, width: 0.75, height: bounds.height).fill()
                CGRect(x: 0, y: pointer.y, width: bounds.width, height: 0.75).fill()
            }
            if showHints {
                let action = (detectWindows ? "拖动框选 · 单击选窗口" : "拖动框选") + (onMultiple != nil ? " · ⇧ 多选" : "")
                let hint = mode == .standard || mode == .demo || mode == .framed ? action + " · R RGB · G HEX · C 自定义 · Esc 取消" : action + " · 松开确认 · Esc 取消"
                drawLabel(mode == .scrolling ? "框选要滚动的内容 · 松开后向下滚动 · 回车复制" : hint, at: CGPoint(x: 18, y: 18))
            }
            drawLoupe(at: pointer)
        }
    }
    private func drawLabel(_ text: String, at origin: CGPoint) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white]
        let size = text.size(withAttributes: attrs)
        NSColor(white: 0.1, alpha: 0.9).setFill()
        NSBezierPath(roundedRect: CGRect(origin: origin, size: CGSize(width: size.width + 16, height: size.height + 8)), xRadius: 5, yRadius: 5).fill()
        text.draw(at: CGPoint(x: origin.x + 8, y: origin.y + 4), withAttributes: attrs)
    }
    private func sample(at point: CGPoint) -> (x: Int, y: Int, code: ColorCode)? {
        guard let bitmap else { return nil }
        let x = min(bitmap.width - 1, max(0, Int(point.x * CGFloat(bitmap.width) / bounds.width)))
        let y = min(bitmap.height - 1, max(0, Int((bounds.height - point.y) * CGFloat(bitmap.height) / bounds.height)))
        guard let pixel = bitmap.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
              let color = NSBitmapImageRep(cgImage: pixel).colorAt(x: 0, y: 0) else { return nil }
        return (x, y, ColorCode(color))
    }
    private func drawLoupe(at p: CGPoint) {
        guard let bitmap, let s = sample(at: p), let cg = NSGraphicsContext.current?.cgContext else { return }
        let x = p.x + 153 < bounds.width ? p.x + 18 : p.x - 151
        let y = p.y > 157 ? p.y - 154 : p.y + 18
        let box = CGRect(x: x, y: y, width: 133, height: 136).integral
        NSColor(white: 0.1, alpha: 0.95).setFill(); NSColor.white.withAlphaComponent(0.75).setStroke()
        let panel = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8); panel.fill(); panel.stroke()
        let src = CGRect(x: s.x - 10, y: s.y - 7, width: 21, height: 15)
        let clipped = src.intersection(CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        if let crop = bitmap.cropping(to: clipped) {
            let target = CGRect(x: box.minX + 3 + (clipped.minX - src.minX) * 6, y: box.maxY - 4 - (clipped.maxY - src.minY) * 6,
                                width: clipped.width * 6, height: clipped.height * 6)
            cg.saveGState(); cg.interpolationQuality = .none; cg.draw(crop, in: target); cg.restoreGState()
            let center = CGRect(x: box.minX + 63, y: box.maxY - 52, width: 6, height: 6)
            NSColor.black.setStroke(); NSBezierPath(rect: center.insetBy(dx: -1, dy: -1)).stroke()
            NSColor.white.setStroke(); NSBezierPath(rect: center).stroke()
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        "X:\(s.x) Y:\(s.y)".draw(at: CGPoint(x: x + 10, y: y + 23), withAttributes: attrs)
        "\(s.code.hex)  \(s.code.name)".draw(at: CGPoint(x: x + 10, y: y + 6), withAttributes: attrs)
    }
}
