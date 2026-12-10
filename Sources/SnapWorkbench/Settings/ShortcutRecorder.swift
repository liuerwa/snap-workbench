import AppKit
import SwiftUI
import Carbon

struct ShortcutRecorder: NSViewRepresentable {
    let action: ShortcutAction
    func makeNSView(context: Context) -> ShortcutButton { ShortcutButton(action: action) }
    func updateNSView(_ nsView: ShortcutButton, context: Context) { nsView.updateTitle() }
}

final class ShortcutButton: NSButton {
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
