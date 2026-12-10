import AppKit

@MainActor
final class RegionSelectionController {
    struct Result { let region: CGRect; let image: NSImage }
    private var panels: [NSPanel] = []
    private var completion: ((Result?) -> Void)?
    private var eventMonitor: Any?
    func select(completion: @escaping (Result?) -> Void) async throws {
        self.completion = completion
        var snapshots: [(NSScreen, NSImage)] = []
        for screen in NSScreen.screens { snapshots.append((screen, try await ScreenCaptureService.capture(region: screen.frame))) }
        NSApp.activate(ignoringOtherApps: true)
        for (screen, image) in snapshots {
            let panel = SelectionPanel(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isOpaque = true
            panel.hasShadow = false
            let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size), image: image)
            view.onSelect = { [weak self] rect in
                guard let self else { return }
                let global = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
                guard let cg = image.bitmapCGImage,
                      let crop = cg.cropping(to: CaptureGeometry.pixelRect(region: global, screen: screen.frame, pixelSize: CGSize(width: cg.width, height: cg.height))) else { self.finish(nil); return }
                self.finish(Result(region: global, image: NSImage(cgImage: crop, size: rect.size)))
            }
            view.onCancel = { [weak self] in self?.finish(nil) }
            panel.contentView = view
            panels.append(panel)
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { self?.finish(nil); return nil }; return event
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
private final class SelectionView: NSView {
    let image: NSImage
    var onSelect: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?
    private var start: CGPoint?
    private var selection: CGRect = .zero
    private var tracking: NSTrackingArea?
    init(frame: CGRect, image: NSImage) { self.image = image; super.init(frame: frame) }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func draw(_ dirtyRect: NSRect) {
        image.draw(in: bounds)
        NSColor.black.withAlphaComponent(0.35).setFill(); bounds.fill()
        if selection.width > 0 && selection.height > 0 {
            NSGraphicsContext.saveGraphicsState(); NSBezierPath(rect: selection).addClip(); image.draw(in: bounds); NSGraphicsContext.restoreGraphicsState()
            NSColor.systemCyan.setStroke(); let path = NSBezierPath(rect: selection); path.lineWidth = 1.5; path.stroke()
            let label = "\(Int(selection.width)) × \(Int(selection.height))  ·  松开截图  ·  Esc 取消"
            drawLabel(label, point: CGPoint(x: max(8, min(selection.minX, bounds.width - 350)), y: min(bounds.height - 32, max(8, selection.maxY + 8))))
        } else { drawLabel("拖动选择截图区域  ·  Esc 取消", point: CGPoint(x: bounds.midX - 140, y: bounds.midY)) }
    }
    private func drawLabel(_ text: String, point: CGPoint) {
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white, .backgroundColor: NSColor.black.withAlphaComponent(0.8)]
        text.draw(at: point, withAttributes: attributes)
    }
    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil); selection = .zero; needsDisplay = true }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let p = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(start.x - p.x), height: abs(start.y - p.y)).intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { if selection.width >= 2 && selection.height >= 2 { onSelect?(selection) } }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) } }
    override func rightMouseDown(with event: NSEvent) { onCancel?() }
}
