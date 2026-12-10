import AppKit

/// A single-display selector. Escape, a tiny drag, or display removal cancels selection.
@MainActor
final class RecordingRegionPicker: NSObject, NSWindowDelegate {
    private var selectionWindow: NSWindow?
    private var completion: ((CGRect?) -> Void)?
    private var screenObserver: NSObjectProtocol?

    func select(on screen: NSScreen, completion: @escaping (CGRect?) -> Void) {
        cancel()
        self.completion = completion
        let window = SelectionWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.level = .screenSaver
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
        let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
        view.onFinish = { [weak self] localRect in
            let global = localRect.map { $0.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY) }
            self?.finish(global)
        }
        window.contentView = view
        selectionWindow = window
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.cancel() } }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
    }

    func cancel() { finish(nil) }
    func windowWillClose(_ notification: Notification) { finish(nil) }

    private func finish(_ rect: CGRect?) {
        let callback = completion
        completion = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        selectionWindow?.delegate = nil
        selectionWindow?.orderOut(nil)
        selectionWindow?.close()
        selectionWindow = nil
        callback?(rect)
    }

    // A borderless NSWindow otherwise refuses key status, so Escape would not reach the view.
    private final class SelectionWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    private final class SelectionView: NSView {
        var onFinish: ((CGRect?) -> Void)?
        private var anchor: CGPoint?
        private var selection: CGRect?
        override var acceptsFirstResponder: Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { anchor = point(event); selection = nil; needsDisplay = true }
        override func mouseDragged(with event: NSEvent) {
            guard let anchor else { return }
            let end = point(event)
            selection = CGRect(x: min(anchor.x, end.x), y: min(anchor.y, end.y),
                               width: abs(end.x - anchor.x), height: abs(end.y - anchor.y))
            needsDisplay = true
        }
        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            if let selection, selection.width >= 4, selection.height >= 4 { onFinish?(selection) }
            else { onFinish?(nil) }
        }
        override func keyDown(with event: NSEvent) {
            if event.keyCode == 53 { onFinish?(nil) } else { super.keyDown(with: event) }
        }
        private func point(_ event: NSEvent) -> CGPoint {
            let p = convert(event.locationInWindow, from: nil)
            return CGPoint(x: min(max(p.x, 0), bounds.width), y: min(max(p.y, 0), bounds.height))
        }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.black.withAlphaComponent(0.40).setFill()
            bounds.fill()
            if let selection {
                NSColor.clear.setFill()
                selection.fill(using: .copy)
                NSColor.systemBlue.setStroke()
                let path = NSBezierPath(rect: selection.insetBy(dx: 1, dy: 1))
                path.lineWidth = 2
                path.stroke()
            }
            let text = selection.map { "\(Int($0.width)) × \(Int($0.height)) 点 · 松开确认 · Esc 取消" }
                ?? "拖动鼠标选择录制区域 · Esc 取消"
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 18, weight: .semibold), .foregroundColor: NSColor.white,
                .backgroundColor: NSColor.black.withAlphaComponent(0.65)
            ]
            (text as NSString).draw(at: CGPoint(x: 24, y: bounds.height - 60), withAttributes: attributes)
        }
    }
}
