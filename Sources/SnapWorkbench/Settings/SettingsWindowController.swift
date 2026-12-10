import AppKit
import SwiftUI
import Carbon
import ServiceManagement

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 630), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "SnapWorkbench 设置"; window.center(); window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SettingsView())
        super.init(window: window)
        window.delegate = self
    }
    required init?(coder: NSCoder) { nil }
    func windowDidResignKey(_ notification: Notification) { finishShortcutRecording() }
    func windowWillClose(_ notification: Notification) { finishShortcutRecording() }
    private func finishShortcutRecording() {
        window?.makeFirstResponder(nil)
        HotkeyManager.isRecordingShortcut = false
        NotificationCenter.default.post(name: .shortcutRecordingChanged, object: nil)
    }
}

private struct SettingsView: View {
    @AppStorage("captureCursor") private var captureCursor = false
    @AppStorage("historyEnabled") private var historyEnabled = false
    @AppStorage("captureDelay") private var captureDelay = 0
    @AppStorage("copyAfterCapture") private var copyAfterCapture = false
    @AppStorage("shortcutErrors") private var shortcutErrors = ""
    @State private var refresh = UUID()
    @State private var startupError = ""
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("SnapWorkbench").font(.title2.bold())
            GroupBox("截图与存储") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("截图包含鼠标指针", isOn: $captureCursor)
                    Toggle("截图后同时复制到剪贴板", isOn: $copyAfterCapture)
                    Toggle("保存本地截图历史（默认关闭）", isOn: $historyEnabled)
                    Picker("截图延时", selection: $captureDelay) { Text("无延时").tag(0); Text("3 秒").tag(3); Text("5 秒").tag(5); Text("10 秒").tag(10) }
                    Text("历史保存在本机 Application Support，最多保留 100 张；可在历史窗口清空。").font(.caption).foregroundStyle(.secondary)
                }.padding(8)
            }
            GroupBox("全局快捷键 · 点击右侧后按下新组合") {
                VStack(spacing: 8) {
                    ForEach(ShortcutAction.allCases, id: \.self) { action in
                        HStack { Text(action.title); Spacer(); ShortcutRecorder(action: action).frame(width: 180, height: 26) }
                    }
                    HStack { Button("恢复默认快捷键") {
                        for action in ShortcutAction.allCases { UserDefaults.standard.removeObject(forKey: "shortcut.\(action.rawValue)") }
                        NotificationCenter.default.post(name: .shortcutsChanged, object: nil); refresh = UUID()
                    }; Spacer() }
                    if !shortcutErrors.isEmpty { Text(shortcutErrors).font(.caption).foregroundStyle(.red) }
                }.padding(8).id(refresh)
            }
            Toggle("登录时启动", isOn: $loginEnabled).onChange(of: loginEnabled) { _, enabled in
                do { if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; startupError = "" }
                catch { startupError = error.localizedDescription; loginEnabled = SMAppService.mainApp.status == .enabled }
            }
            if !startupError.isEmpty { Text(startupError).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("屏幕录制权限设置") { openPrivacy("Privacy_ScreenCapture") }
                Button("麦克风权限设置") { openPrivacy("Privacy_Microphone") }
                Spacer()
            }
            Text("图片、文字识别与录制均在本机处理。首次录屏请先授予系统权限。").font(.caption).foregroundStyle(.secondary)
        }.padding(22).frame(width: 560)
    }
    private func openPrivacy(_ anchor: String) { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) } }
}

private struct ShortcutRecorder: NSViewRepresentable {
    let action: ShortcutAction
    func makeNSView(context: Context) -> ShortcutButton { ShortcutButton(action: action) }
    func updateNSView(_ nsView: ShortcutButton, context: Context) { nsView.updateTitle() }
}

private final class ShortcutButton: NSButton {
    let shortcutAction: ShortcutAction
    private var listening = false {
        didSet {
            HotkeyManager.isRecordingShortcut = listening
            NotificationCenter.default.post(name: .shortcutRecordingChanged, object: nil)
        }
    }
    init(action: ShortcutAction) {
        shortcutAction = action
        super.init(frame: .zero)
        bezelStyle = .rounded; target = self; self.action = #selector(startRecording); updateTitle()
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    func updateTitle() { title = listening ? "请按组合键 · Esc 取消" : ShortcutBinding.load(shortcutAction).display }
    @objc private func startRecording() { window?.makeFirstResponder(self); listening = true; updateTitle() }
    override func resignFirstResponder() -> Bool { listening = false; updateTitle(); return super.resignFirstResponder() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { if listening { keyDown(with: event); return true }; return super.performKeyEquivalent(with: event) }
    override func keyDown(with event: NSEvent) {
        guard listening else { super.keyDown(with: event); return }
        if event.keyCode == 53 { listening = false; updateTitle(); return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.command, .control, .option]).isEmpty else { NSSound.beep(); return }
        var modifiers: UInt32 = 0; var label = ""
        if flags.contains(.control) { modifiers |= UInt32(controlKey); label += "⌃" }
        if flags.contains(.option) { modifiers |= UInt32(optionKey); label += "⌥" }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey); label += "⇧" }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey); label += "⌘" }
        let characters = event.charactersIgnoringModifiers?.uppercased() ?? ""
        label += characters.isEmpty ? "Key \(event.keyCode)" : characters
        let binding = ShortcutBinding(keyCode: UInt32(event.keyCode), modifiers: modifiers, display: label)
        let duplicate = ShortcutAction.allCases.contains { $0 != shortcutAction && ShortcutBinding.load($0).keyCode == binding.keyCode && ShortcutBinding.load($0).modifiers == binding.modifiers }
        guard !duplicate else { title = "此组合已用于其他操作"; NSSound.beep(); return }
        if let data = try? JSONEncoder().encode(binding) { UserDefaults.standard.set(data, forKey: "shortcut.\(shortcutAction.rawValue)") }
        listening = false; updateTitle(); NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
    }
}
