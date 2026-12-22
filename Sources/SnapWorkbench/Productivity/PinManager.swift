import AppKit

/// A separate status item remains reachable even when every pin ignores mouse events.
@MainActor
final class PinManager: NSObject {
    static let shared = PinManager()

    private var pins: [UUID: PinWindowController] = [:]
    private var statusItem: NSStatusItem?
    private var nextNumber = 1

    var edit: ((NSImage, @escaping (NSImage) -> Void) -> Void)?
    @objc func toggleAll() {
        let hide = pins.values.contains { $0.window?.isVisible == true }
        for pin in pins.values {
            if hide { pin.window?.orderOut(nil) } else { pin.window?.orderFrontRegardless() }
        }
    }
    func pin(_ image: NSImage, remember: Bool = true) {
        guard image.bitmapCGImage != nil, image.size.width > 0, image.size.height > 0 else { return }
        if remember { HistoryStore.pins.add(image: image) }
        ensureRecoveryMenu()
        let id = UUID()
        let controller = PinWindowController(image: image, title: "贴图 \(nextNumber)") { [weak self] in
            self?.removePin(id)
        }
        nextNumber += 1
        pins[id] = controller
        controller.onStateChange = { [weak self] in self?.rebuildMenu() }
        controller.showWindow(nil)
        controller.window?.orderFrontRegardless()
        rebuildMenu()
    }

    private func ensureRecoveryMenu() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "贴图"
        item.button?.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "贴图管理")
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip = "管理贴图；可恢复锁定或鼠标穿透的贴图"
        // An app menu-bar item can otherwise be hidden with Command-drag.
        item.behavior = []
        statusItem = item
    }

    private func rebuildMenu() {
        let menu = NSMenu(title: "贴图管理")
        let recover = NSMenuItem(title: "恢复全部贴图交互并移回屏幕", action: #selector(unlockAll), keyEquivalent: "")
        recover.target = self
        menu.addItem(recover)
        let toggle = NSMenuItem(title: "隐藏 / 显示全部贴图", action: #selector(toggleAll), keyEquivalent: "")
        toggle.target = self; menu.addItem(toggle)
        menu.addItem(.separator())
        for controller in pins.values.sorted(by: { $0.pinTitle.localizedStandardCompare($1.pinTitle) == .orderedAscending }) {
            let item = NSMenuItem(title: controller.pinTitle, action: nil, keyEquivalent: "")
            item.submenu = controller.makeMenu()
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let close = NSMenuItem(title: "关闭全部贴图", action: #selector(closeAll), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
        statusItem?.menu = menu
    }

    private func removePin(_ id: UUID) {
        pins.removeValue(forKey: id)
        if pins.isEmpty, let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        } else {
            rebuildMenu()
        }
    }

    @objc func unlockAll() {
        for controller in pins.values { controller.restoreInteraction() }
        rebuildMenu()
    }

    @objc func closeAll() {
        // Closing a window mutates the dictionary through its delegate.
        for controller in Array(pins.values) { controller.close() }
    }
}

/// Geometry is independent of AppKit event handling so zoom behavior can be tested.
enum PinGeometry {
    static func fittedSize(_ size: CGSize, in available: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0, available.width > 0, available.height > 0 else {
            return CGSize(width: 160, height: 120)
        }
        let factor = min(1, available.width / size.width, available.height / size.height)
        return CGSize(width: size.width * factor, height: size.height * factor)
    }

    static func scaledFrame(_ frame: CGRect, by proposedFactor: CGFloat, anchor: CGPoint) -> CGRect {
        guard frame.width > 0, frame.height > 0, proposedFactor.isFinite, proposedFactor > 0 else { return frame }
        let smallest = min(frame.width, frame.height)
        let largest = max(frame.width, frame.height)
        let lowerBound = min(32 / smallest, 8192 / largest)
        let factor = min(max(proposedFactor, lowerBound), 8192 / largest)
        let fractionX = min(1, max(0, (anchor.x - frame.minX) / frame.width))
        let fractionY = min(1, max(0, (anchor.y - frame.minY) / frame.height))
        let size = CGSize(width: frame.width * factor, height: frame.height * factor)
        return CGRect(x: anchor.x - fractionX * size.width, y: anchor.y - fractionY * size.height,
                      width: size.width, height: size.height)
    }
}

@MainActor
private final class PinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class PinWindowController: NSWindowController, NSWindowDelegate {
    let pinTitle: String
    var onStateChange: (() -> Void)?
    private var image: NSImage
    private let onClose: () -> Void
    private var isLocked = false

    init(image: NSImage, title: String, onClose: @escaping () -> Void) {
        self.image = image
        self.pinTitle = title
        self.onClose = onClose
        let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let size = PinGeometry.fittedSize(image.size, in: CGSize(width: visible.width * 0.7, height: visible.height * 0.7))
        let frame = CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                           width: size.width, height: size.height)
        let panel = PinPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = title
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = !UserDefaults.standard.bool(forKey: "pinNoShadow")
        panel.isMovableByWindowBackground = false
        super.init(window: panel)
        panel.delegate = self
        let view = PinImageView(frame: CGRect(origin: .zero, size: size))
        view.image = image
        view.imageScaling = .scaleAxesIndependently
        view.imageAlignment = .alignCenter
        view.toolTip = "拖动移动，滚轮缩放，右键管理；菜单栏“贴图”可恢复鼠标穿透"
        view.owner = self
        panel.contentView = view
        view.wantsLayer = true; view.layer?.masksToBounds = true
        view.layer?.cornerRadius = UserDefaults.standard.double(forKey: "pinRadius")
        if UserDefaults.standard.bool(forKey: "pinBorder") { toggleBorder() }
        if UserDefaults.standard.bool(forKey: "pinLocalSpace") { toggleDesktop() }
    }

    required init?(coder: NSCoder) { fatalError("不支持从归档创建贴图窗口") }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: pinTitle)
        func add(_ title: String, _ action: Selector, state: Bool? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            if let state { item.state = state ? .on : .off }
            menu.addItem(item)
        }
        add("恢复交互并移回屏幕", #selector(restoreInteraction))
        menu.addItem(.separator())
        add("标注…（编辑后点贴图更新）", #selector(editPin))
        add("复制图片", #selector(copyImage))
        add("保存图片…", #selector(saveImage))
        let opacityItem = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu(title: "透明度")
        for percent in [100, 80, 60, 40, 20] {
            let item = NSMenuItem(title: "\(percent)%", action: #selector(setOpacity(_:)), keyEquivalent: "")
            item.target = self
            item.tag = percent
            item.state = abs((window?.alphaValue ?? 1) - CGFloat(percent) / 100) < 0.01 ? .on : .off
            opacityMenu.addItem(item)
        }
        opacityItem.submenu = opacityMenu
        menu.addItem(opacityItem)
        add("阴影", #selector(toggleShadow), state: window?.hasShadow == true)
        add("边框", #selector(toggleBorder), state: (window?.contentView?.layer?.borderWidth ?? 0) > 0)
        add("圆角", #selector(toggleRadius), state: (window?.contentView?.layer?.cornerRadius ?? 0) > 0)
        add("在所有桌面显示", #selector(toggleDesktop), state: window?.collectionBehavior.contains(.canJoinAllSpaces) == true)
        add("锁定位置和缩放", #selector(toggleLock), state: isLocked)
        add("鼠标穿透（从菜单栏恢复）", #selector(togglePassthrough), state: window?.ignoresMouseEvents ?? false)
        menu.addItem(.separator())
        add("关闭贴图", #selector(closePin))
        return menu
    }

    func drag(with event: NSEvent) {
        guard !isLocked else { return }
        window?.performDrag(with: event)
    }

    func zoom(with event: NSEvent) {
        guard !isLocked, let window else { return }
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.008 : 0.08)
        let factor = exp(min(0.5, max(-0.5, delta)))
        let anchor = window.convertPoint(toScreen: event.locationInWindow)
        window.setFrame(PinGeometry.scaledFrame(window.frame, by: factor, anchor: anchor), display: true)
    }

    @objc func restoreInteraction() {
        guard let window else { return }
        isLocked = false
        window.ignoresMouseEvents = false
        window.alphaValue = 1
        let visible = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        if let visible {
            let size = PinGeometry.fittedSize(window.frame.size, in: CGSize(width: visible.width * 0.9, height: visible.height * 0.9))
            window.setFrame(CGRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2,
                                   width: size.width, height: size.height), display: true)
        }
        window.orderFrontRegardless()
        onStateChange?()
    }

    @objc private func editPin() {
        PinManager.shared.edit?(image) { [weak self] updated in
            guard let self else { return }
            self.image = updated
            (self.window?.contentView as? NSImageView)?.image = updated
            HistoryStore.pins.add(image: updated)
        }
    }
    @objc private func toggleShadow() { window?.hasShadow.toggle(); onStateChange?() }
    @objc private func toggleBorder() {
        guard let layer = window?.contentView?.layer else { return }
        layer.borderWidth = layer.borderWidth > 0 ? 0 : 2; layer.borderColor = NSColor.systemBlue.cgColor; onStateChange?()
    }
    @objc private func toggleRadius() {
        guard let layer = window?.contentView?.layer else { return }
        layer.cornerRadius = layer.cornerRadius > 0 ? 0 : 12; window?.invalidateShadow(); onStateChange?()
    }
    @objc private func toggleDesktop() {
        guard let window else { return }
        if window.collectionBehavior.contains(.canJoinAllSpaces) { window.collectionBehavior.remove(.canJoinAllSpaces) }
        else { window.collectionBehavior.insert(.canJoinAllSpaces) }
        onStateChange?()
    }
    @objc private func copyImage() { ImageFileService.copy(image) }
    @objc private func saveImage() {
        NSApp.activate(ignoringOtherApps: true)
        do { try ImageFileService.save(image) }
        catch { ProductivityWindowSupport.showError(error.localizedDescription, for: window) }
    }
    @objc private func closePin() { close() }
    @objc private func toggleLock() { isLocked.toggle(); onStateChange?() }
    @objc private func togglePassthrough() {
        window?.ignoresMouseEvents.toggle()
        onStateChange?()
    }
    @objc private func setOpacity(_ sender: NSMenuItem) {
        window?.alphaValue = CGFloat(sender.tag) / 100
        onStateChange?()
    }
    func windowWillClose(_ notification: Notification) { onClose() }
}

@MainActor
private final class PinImageView: NSImageView {
    weak var owner: PinWindowController?
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { rightMouseDown(with: event) }
        else { owner?.drag(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = owner?.makeMenu() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    override func scrollWheel(with event: NSEvent) { owner?.zoom(with: event) }
}
