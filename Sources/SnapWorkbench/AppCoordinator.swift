import AppKit
import AVFoundation
import ScreenCaptureKit
import UniformTypeIdentifiers

@MainActor
final class AppCoordinator: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var hotkeys: HotkeyManager!
    private var retainedWindows: [NSWindowController] = []
    private let selection = RegionSelectionController()
    private weak var liveScroll: LiveScrollController?
    private var selecting = false
    private var capturing = false
    private var terminating = false
    private var sampler: NSColorSampler?
    private var shortcutsObserver: NSObjectProtocol?
    private var windowObserver: NSObjectProtocol?
    private var workbench: WorkbenchWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        SnapTheme.applyAppearance()
        AppUpdates.shared.start()
        setupMainMenu()
        PinManager.shared.edit = { [weak self] image, update in self?.openEditor(image, updatePin: update) }
        selection.onMultiple = { [weak self] ids, screen, region in
            self?.runCapture(skipDelay: true) { try await ScreenCaptureService.capture(ids: ids, screen: screen, region: region) }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "SnapWorkbench")
        statusItem.button?.toolTip = "SnapWorkbench 截图工具"
        statusItem.menu = makeStatusMenu()
        hotkeys = HotkeyManager(); hotkeys.onAction = { [weak self] action in self?.perform(action) }
        shortcutsObserver = NotificationCenter.default.addObserver(forName: .shortcutsChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.hotkeys.register(); self?.statusItem.menu = self?.makeStatusMenu() }
        }
        windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            Task { @MainActor in self?.retainedWindows.removeAll { $0.window === window } }
        }
        if CommandLine.arguments.contains("--demo") { showWelcome(); openEditor(Self.demoImage()) }
        else if !UserDefaults.standard.bool(forKey: "hasLaunched") { showWelcome(); UserDefaults.standard.set(true, forKey: "hasLaunched") }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !terminating else { return .terminateLater }
        terminating = true
        selection.cancel()
        liveScroll?.close()
        Task {
            await AudioMemoController.shared.finishForTermination()
            await RecordingWindowController.prepareForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func application(_ sender: NSApplication, openFiles filenames: [String]) { for name in filenames { if let image = NSImage(contentsOfFile: name) { openEditor(image) } }; sender.reply(toOpenOrPrint: .success) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { if !flag { showWelcome() }; return true }
    private func setupMainMenu() {
        let root = NSMenu()
        let app = NSMenuItem(); let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 SnapWorkbench", action: #selector(showAbout), keyEquivalent: "")
        appMenu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        let updateItem = NSMenuItem(title: "检查更新…", action: #selector(AppUpdates.checkForUpdates(_:)), keyEquivalent: "")
        updateItem.target = AppUpdates.shared; appMenu.addItem(updateItem)
        appMenu.addItem(.separator()); appMenu.addItem(withTitle: "退出 SnapWorkbench", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = appMenu; root.addItem(app)
        let edit = NSMenuItem(); let editMenu = NSMenu(title: "编辑")
        for (title, selector, key) in [("撤销", Selector(("undo:")), "z"), ("剪切", #selector(NSText.cut(_:)), "x"), ("复制", #selector(NSText.copy(_:)), "c"), ("粘贴", #selector(NSText.paste(_:)), "v"), ("全选", #selector(NSText.selectAll(_:)), "a")] { editMenu.addItem(withTitle: title, action: selector, keyEquivalent: key) }
        let redo = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "z"); redo.keyEquivalentModifierMask = [.command, .shift]; editMenu.insertItem(redo, at: 1)
        edit.submenu = editMenu; root.addItem(edit)
        let tools = NSMenuItem(); let toolsMenu = NSMenu(title: "工具")
        for action in ShortcutAction.allCases {
            let item = NSMenuItem(title: action.title, action: #selector(menuAction(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = action.rawValue; toolsMenu.addItem(item)
        }
        toolsMenu.addItem(.separator())
        for (title, action) in [("打开图片…", #selector(openImage)), ("编辑剪贴板图片", #selector(openClipboard)), ("图片手动拼接…", #selector(manualStitch)), ("截图历史…", #selector(showHistory)), ("恢复全部贴图交互", #selector(unlockPins)), ("关闭全部贴图", #selector(closePins)), ("打开工作台…", #selector(showWelcome)), ("使用指南…", #selector(showGuide))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: ""); item.target = self; toolsMenu.addItem(item)
        }
        tools.submenu = toolsMenu; root.addItem(tools)
        NSApp.mainMenu = root
    }
    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu(); menu.delegate = self
        func shortcut(_ action: ShortcutAction, symbol: String, in target: NSMenu) {
            let item = NSMenuItem(title: action.title, action: #selector(menuAction(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = action.rawValue
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.badge = NSMenuItemBadge(string: ShortcutBinding.load(action).display)
            target.addItem(item)
        }
        func entry(_ title: String, _ symbol: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self; menu.addItem(item)
        }
        shortcut(.region, symbol: "viewfinder", in: menu)
        shortcut(.quick, symbol: "bolt", in: menu)
        shortcut(.scrolling, symbol: "arrow.up.and.down.square", in: menu)
        let more = NSMenuItem(title: "更多截图模式", action: nil, keyEquivalent: "")
        more.image = NSImage(systemSymbolName: "rectangle.on.rectangle", accessibilityDescription: nil)
        let modes = NSMenu()
        for action in [ShortcutAction.preset, .lastRegion, .cursorWindow, .screen, .framed, .window] {
            shortcut(action, symbol: "camera", in: modes)
        }
        more.submenu = modes; menu.addItem(more)
        menu.addItem(.separator())
        shortcut(.pinClipboard, symbol: "pin", in: menu)
        shortcut(.pinLibrary, symbol: "photo.stack", in: menu)
        shortcut(.togglePins, symbol: "eye", in: menu)
        shortcut(.color, symbol: "eyedropper", in: menu)
        shortcut(.recording, symbol: "video", in: menu)
        shortcut(.audio, symbol: "mic", in: menu)
        shortcut(.translate, symbol: "character.bubble", in: menu)
        shortcut(.ocr, symbol: "text.viewfinder", in: menu)
        menu.addItem(.separator())
        entry("打开图片…", "folder", #selector(openImage))
        entry("编辑剪贴板图片", "clipboard", #selector(openClipboard))
        entry("图片手动拼接…", "square.stack", #selector(manualStitch))
        entry("截图历史…", "clock.arrow.circlepath", #selector(showHistory))
        entry("恢复全部贴图交互", "lock.open", #selector(unlockPins))
        entry("关闭全部贴图", "xmark.rectangle", #selector(closePins))
        menu.addItem(.separator())
        entry("打开工作台…", "sidebar.left", #selector(showWelcome))
        entry("设置…", "gearshape", #selector(showSettings))
        entry("使用指南…", "book", #selector(showGuide))
        entry("关于 SnapWorkbench", "info.circle", #selector(showAbout))
        let updateItem = NSMenuItem(title: "检查更新…", action: #selector(AppUpdates.checkForUpdates(_:)), keyEquivalent: "")
        updateItem.target = AppUpdates.shared; menu.addItem(updateItem)
        menu.addItem(.separator()); menu.addItem(withTitle: "退出", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }
    @objc private func menuAction(_ sender: NSMenuItem) { if let raw = sender.representedObject as? String, let action = ShortcutAction(rawValue: raw) { perform(action) } }
    func perform(_ action: ShortcutAction) {
        guard !terminating, !selecting else { return }
        if let liveScroll, liveScroll.window?.isVisible == true {
            if action == .scrolling { liveScroll.finish(.copy) }
            else { liveScroll.window?.makeKeyAndOrderFront(nil); NSSound.beep() }
            return
        }
        switch action {
        case .region: captureRegion(.standard)
        case .quick: captureRegion(.quick)
        case .preset: captureRegion(.preset)
        case .framed: captureRegion(.framed)
        case .audio:
            NSApp.activate(ignoringOtherApps: true); AudioMemoController.shared.showWindow(nil)
        case .translate:
            if #available(macOS 14.4, *) { captureRegion(.translate) }
            else { showError(AppError.message("截图翻译需要 macOS 14.4 或更高版本。")) }
        case .ocr: captureRegion(.ocr)
        case .togglePins: PinManager.shared.toggleAll()
        case .pinLibrary: present(HistoryWindowController(store: .pins) { PinManager.shared.pin($0, remember: false) })
        case .pinClipboard: handleWorkbench(.pinClipboard)
        case .scrolling: captureRegion(.scrolling)
        case .cursorWindow:
            runCapture {
                try ScreenCaptureService.requirePermission()
                let pointer = NSEvent.mouseLocation
                let quartzPoint = CGPoint(x: pointer.x, y: NSScreen.screens[0].frame.maxY - pointer.y)
                guard let target = ScreenCaptureService.visibleWindows().first(where: { $0.frame.contains(quartzPoint) }),
                      let window = try await ScreenCaptureService.windows().first(where: { $0.windowID == target.id }) else {
                    throw AppError.message("光标下没有可截取的窗口。")
                }
                return try await ScreenCaptureService.capture(window: window)
            }
        case .screen: runCapture { try await ScreenCaptureService.capture() }
        case .lastRegion:
            guard let string = UserDefaults.standard.string(forKey: "lastRegion") else { showError(AppError.message("还没有上次选区，请先完成一次区域截图。")); return }
            let rect = NSRectFromString(string)
            guard NSScreen.screens.contains(where: { $0.frame.contains(rect) }) else { showError(AppError.message("上次选区不在当前屏幕中，请重新选择。")); return }
            runCapture { try await ScreenCaptureService.capture(region: rect) }
        case .window:
            Task { do { try await delay(); let windows = try await ScreenCaptureService.windows(); guard !windows.isEmpty else { throw AppError.message("没有可截取的窗口。") }; present(WindowPickerController(windows: windows) { [weak self] window in self?.runCapture(skipDelay: true) { try await ScreenCaptureService.capture(window: window) } }) } catch { showError(error) } }
        case .recording: present(RecordingWindowController())
        case .color:
            guard sampler == nil else { return }
            sampler = NSColorSampler(); sampler?.show { [weak self] color in
                Task { @MainActor in if let color { self?.present(ColorResultWindowController(color: color)) }; self?.sampler = nil }
            }
        }
    }
    private let countdown = AVSpeechSynthesizer()
    private func delay() async throws {
        let seconds = min(10, max(0, UserDefaults.standard.integer(forKey: "captureDelay")))
        guard seconds > 0 else { return }
        defer { statusItem.length = NSStatusItem.squareLength; statusItem.button?.title = ""; statusItem.button?.toolTip = "SnapWorkbench 截图工具" }
        statusItem.length = 44
        for remaining in stride(from: seconds, through: 1, by: -1) {
            if UserDefaults.standard.bool(forKey: "delayVoice") {
                let speech = AVSpeechUtterance(string: String(remaining))
                speech.voice = AVSpeechSynthesisVoice(language: "zh-CN")
                countdown.stopSpeaking(at: .immediate)
                countdown.speak(speech)
            } else if UserDefaults.standard.bool(forKey: "delaySound") { NSSound(named: "Pop")?.play() }
            statusItem.button?.title = "\(remaining)"
            statusItem.button?.toolTip = "\(remaining) 秒后截图"
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
    private func captureRegion(_ mode: RegionSelectionController.Mode) {
        guard !selecting, !capturing else { NSSound.beep(); return }
        selecting = true
        Task {
            do {
                if mode != .demo { try await delay() }
                guard !terminating else { return }
                try await selection.select(mode: mode) { [weak self] result in
                    guard let self else { return }
                    self.selecting = false
                    guard let result, !self.terminating else { return }
                    if mode != .demo { UserDefaults.standard.set(NSStringFromRect(result.region), forKey: "lastRegion") }
                    if result.output == .scrolling {
                        if UserDefaults.standard.bool(forKey: "advancedScrollPanel") {
                            self.present(ScrollingCaptureWindowController(region: result.region) { [weak self] image in self?.received(image) })
                        } else {
                            // The workbench is excluded from capture but could swallow wheel events.
                            if let window = self.workbench?.window, window.isVisible, window.frame.intersects(result.region) {
                                window.orderOut(nil)
                            }
                            let live = LiveScrollController(region: result.region, first: result.image) { [weak self] image, output in
                                self?.deliver(image, to: output)
                            }
                            self.liveScroll = live
                            self.present(live)
                        }
                        return
                    }
                    do {
                        let image = [.ocr, .translate].contains(result.output) ? result.image : try CaptureEffects(framed: mode == .framed).apply(to: result.image)
                        self.deliver(image, to: result.output)
                    } catch { self.showError(error) }
                }
            } catch { selecting = false; showError(error) }
        }
    }
    private func deliver(_ image: NSImage, to output: CaptureOutput) {
        HistoryStore.shared.add(image: image)
        if UserDefaults.standard.bool(forKey: "captureSound") { NSSound(named: "Tink")?.play() }
        switch output {
        case .copy:
            ImageFileService.copy(image)
            if UserDefaults.standard.bool(forKey: "saveOnCopy") {
                do { _ = try ImageFileService.saveAutomatically(image) } catch { showError(error) }
            }
        case .open:
            Task {
                do {
                    let url = try ImageFileService.saveAutomatically(image)
                    if UserDefaults.standard.bool(forKey: "copyOnSave") { ImageFileService.copy(image) }
                    try await ImageFileService.openSaved(url)
                } catch { showError(error) }
            }
        case .save: do { try ImageFileService.save(image) } catch { showError(error) }
        case .pin: PinManager.shared.pin(image)
        case .translate: recognize(image, translate: true)
        case .ocr: recognize(image)
        case .editor:
            if UserDefaults.standard.bool(forKey: "copyAfterCapture") { ImageFileService.copy(image) }
            openEditor(image)
        case .scrolling: break // Requires a live region, handled before dispatch.
        }
    }
    private func runCapture(skipDelay: Bool = false, _ operation: @escaping () async throws -> NSImage) {
        guard !capturing, !selecting else { NSSound.beep(); return }; capturing = true
        Task { defer { capturing = false }; do { if !skipDelay { try await delay() }; received(try await operation()) } catch { showError(error) } }
    }
    private func received(_ image: NSImage) {
        deliver(image, to: .editor)
    }
    private func openEditor(_ image: NSImage, updatePin: ((NSImage) -> Void)? = nil) {
        present(AnnotationEditorWindowController(image: image) { [weak self] action, output in
            guard let self else { return }
            switch action {
            case .copy: ImageFileService.copy(output)
            case .save: do { try ImageFileService.save(output) } catch { self.showError(error) }
            case .pin: if let updatePin { updatePin(output) } else { PinManager.shared.pin(output) }
            case .ocr: self.recognize(output)
            }
        })
    }
    private func present(_ controller: NSWindowController) {
        retainedWindows.append(controller); controller.showWindow(nil); NSApp.activate(ignoringOtherApps: true); controller.window?.makeKeyAndOrderFront(nil)
    }
    private func showError(_ error: Error) { NSApp.activate(ignoringOtherApps: true); let alert = NSAlert(); alert.messageText = "操作未完成"; alert.informativeText = error.localizedDescription; alert.addButton(withTitle: "好"); alert.runModal() }
    @objc private func openImage() { let panel = NSOpenPanel(); panel.allowedContentTypes = [.image]; panel.allowsMultipleSelection = true; NSApp.activate(ignoringOtherApps: true); if panel.runModal() == .OK { for url in panel.urls { if let image = NSImage(contentsOf: url) { openEditor(image) } else { showError(AppError.message("无法读取图片：\(url.lastPathComponent)")) } } } }
    @objc private func openClipboard() { if let image = NSImage(pasteboard: .general) { openEditor(image) } else { showError(AppError.message("剪贴板中没有图片。")) } }
    @objc private func manualStitch() { present(ScrollingCaptureWindowController { [weak self] image in self?.received(image) }) }
    @objc private func showHistory() { present(HistoryWindowController { [weak self] image in self?.openEditor(image) }) }
    @objc private func showSettings() { showWorkbench(section: .general) }
    @objc private func unlockPins() { PinManager.shared.unlockAll() }
    @objc private func closePins() { PinManager.shared.closeAll() }
    @objc private func showWelcome() { showWorkbench(section: .capture) }
    @objc private func showGuide() { showWorkbench(section: .guide) }
    private func showWorkbench(section: WorkbenchSection) {
        if workbench == nil {
            workbench = WorkbenchWindowController { [weak self] command in self?.handleWorkbench(command) }
        }
        workbench?.select(section)
        workbench?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        workbench?.window?.makeKeyAndOrderFront(nil)
    }
    private func handleWorkbench(_ command: WorkbenchCommand) {
        switch command {
        case .shortcut(let action): perform(action)
        case .openImage: openImage()
        case .clipboard: openClipboard()
        case .sample: openEditor(Self.demoImage())
        case .demoSelection: captureRegion(.demo)
        case .framedScreen:
            runCapture {
                let screen = try await ScreenCaptureService.capture()
                return try CaptureEffects(framed: true).apply(to: screen)
            }
        case .stitch: manualStitch()
        case .history: showHistory()
        case .unlockPins: unlockPins()
        case .closePins: closePins()
        case .pinClipboard:
            if let image = NSImage(pasteboard: .general) { PinManager.shared.pin(image) }
            else { showError(AppError.message("剪贴板中没有图片。")) }
        case .ocrClipboard:
            if let image = NSImage(pasteboard: .general) { recognize(image) }
            else { showError(AppError.message("剪贴板中没有图片。")) }
        case .ocrImage:
            let panel = NSOpenPanel(); panel.allowedContentTypes = [.image]
            if panel.runModal() == .OK, let url = panel.url {
                if let image = NSImage(contentsOf: url) { recognize(image) }
                else { showError(AppError.message("无法读取图片：\(url.lastPathComponent)")) }
            }
        }
    }
    private weak var continuousResult: OCRResultWindowController?
    private func recognize(_ image: NSImage, translate: Bool = false) {
        Task {
            do {
                let defaults = UserDefaults.standard
                let continuous = !translate && defaults.bool(forKey: "continuousOCR")
                let text = try await OCRService.recognize(image: image, preferQR: !defaults.bool(forKey: "skipQR"), joinLines: defaults.bool(forKey: "ocrJoinLines"))
                if continuous, !text.isEmpty, let existing = continuousResult, existing.window?.isVisible == true {
                    existing.append(text); existing.window?.makeKeyAndOrderFront(nil); return
                }
                let result = OCRResultWindowController(text: text)
                if continuous { continuousResult = result }
                present(result)
                if translate { result.showTranslation() }
            }
            catch { showError(error) }
        }
    }
    @objc private func showAbout() { NSApp.orderFrontStandardAboutPanel(options: [.applicationName: "SnapWorkbench", .applicationVersion: AppUpdates.versionLabel, .credits: NSAttributedString(string: "原生截图 · 标注 · 贴图 · OCR · 翻译 · 长截图 · 录屏 · 录音")]); NSApp.activate(ignoringOtherApps: true) }
    static func demoImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 960, height: 600)); image.lockFocus()
        NSColor(calibratedRed: 0.06, green: 0.09, blue: 0.17, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: 960, height: 600).fill()
        NSColor(calibratedRed: 0.12, green: 0.2, blue: 0.3, alpha: 1).setFill(); NSBezierPath(roundedRect: NSRect(x: 50, y: 60, width: 860, height: 480), xRadius: 24, yRadius: 24).fill()
        "SnapWorkbench".draw(at: NSPoint(x: 90, y: 430), withAttributes: [.font: NSFont.systemFont(ofSize: 48, weight: .bold), .foregroundColor: NSColor.white])
        "截图 · 标注 · 贴图 · OCR".draw(at: NSPoint(x: 94, y: 365), withAttributes: [.font: NSFont.systemFont(ofSize: 27), .foregroundColor: NSColor.systemCyan])
        "选择工具后，在图片上拖动即可标注。".draw(at: NSPoint(x: 94, y: 290), withAttributes: [.font: NSFont.systemFont(ofSize: 22), .foregroundColor: NSColor.white])
        "Test text: Hello, macOS!  1234567890".draw(at: NSPoint(x: 94, y: 235), withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 20, weight: .regular), .foregroundColor: NSColor.white])
        NSColor.systemOrange.setFill(); NSBezierPath(roundedRect: NSRect(x: 94, y: 115, width: 250, height: 60), xRadius: 14, yRadius: 14).fill()
        "让截图更顺手".draw(at: NSPoint(x: 125, y: 133), withAttributes: [.font: NSFont.systemFont(ofSize: 24, weight: .semibold), .foregroundColor: NSColor.black])
        image.unlockFocus(); return image
    }
}
