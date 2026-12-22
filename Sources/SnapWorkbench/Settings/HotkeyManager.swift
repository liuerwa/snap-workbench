import AppKit
import Carbon

enum ShortcutAction: String, CaseIterable, Codable {
    case region, window, screen, scrolling, recording, color, lastRegion
    case quick, preset, cursorWindow, framed, ocr, pinClipboard, audio, translate, pinLibrary, togglePins
    var title: String {
        switch self {
        case .region: return "截图（标准模式）"
        case .quick: return "截图（快速复制）"
        case .preset: return "预设区域尺寸截图"
        case .cursorWindow: return "截图光标下的窗口"
        case .framed: return "带壳截图"
        case .window: return "选择窗口截图"
        case .screen: return "全屏截图"
        case .scrolling: return "长截图"
        case .recording: return "录屏与裁剪"
        case .color: return "屏幕取色"
        case .lastRegion: return "截图上次区域"
        case .audio: return "录音"
        case .translate: return "截图翻译"
        case .ocr: return "截图 OCR"
        case .pinLibrary: return "贴图库"
        case .togglePins: return "隐藏 / 显示全部贴图"
        case .pinClipboard: return "贴出剪贴板图片"
        }
    }
    static let captureModes: [Self] = [.region, .quick, .preset, .lastRegion, .cursorWindow, .screen, .framed, .window, .scrolling]
}

struct ShortcutBinding: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var display: String
    static func defaults(for action: ShortcutAction) -> Self {
        let key: (Int, String)
        switch action {
        case .region: key = (kVK_ANSI_1, "1")
        case .window: key = (kVK_ANSI_2, "2")
        case .screen: key = (kVK_ANSI_3, "3")
        case .scrolling: key = (kVK_ANSI_4, "4")
        case .recording: key = (kVK_ANSI_5, "5")
        case .color: key = (kVK_ANSI_6, "6")
        case .lastRegion: key = (kVK_ANSI_7, "7")
        case .quick: key = (kVK_ANSI_8, "8")
        case .preset: key = (kVK_ANSI_9, "9")
        case .cursorWindow: key = (kVK_ANSI_0, "0")
        case .framed: key = (kVK_ANSI_F, "F")
        case .audio: key = (kVK_ANSI_A, "A")
        case .translate: key = (kVK_ANSI_T, "T")
        case .ocr: key = (kVK_ANSI_O, "O")
        case .pinLibrary: key = (kVK_ANSI_L, "L")
        case .togglePins: key = (kVK_ANSI_H, "H")
        case .pinClipboard: key = (kVK_ANSI_P, "P")
        }
        return Self(keyCode: UInt32(key.0), modifiers: UInt32(controlKey | shiftKey), display: "⌃⇧" + key.1)
    }
    static func load(_ action: ShortcutAction) -> Self {
        guard let data = UserDefaults.standard.data(forKey: "shortcut.\(action.rawValue)"), let binding = try? JSONDecoder().decode(Self.self, from: data) else { return defaults(for: action) }
        return binding
    }
}

extension Notification.Name {
    static let shortcutsChanged = Notification.Name("SnapWorkbench.shortcutsChanged")
    static let shortcutRecordingChanged = Notification.Name("SnapWorkbench.shortcutRecordingChanged")
}

@MainActor
final class HotkeyManager {
    static var isRecordingShortcut = false
    private var refs: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var localMonitor: Any?
    private var recordingObserver: NSObjectProtocol?
    var onAction: ((ShortcutAction) -> Void)?
    private(set) var errors: [String] = []
    init() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == 0x534E4150 else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                let index = Int(id.id) - 1
                guard ShortcutAction.allCases.indices.contains(index) else { return }
                manager.onAction?(ShortcutAction.allCases[index])
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !Self.isRecordingShortcut, !event.isARepeat else { return event }
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            var modifiers: UInt32 = 0
            if flags.contains(.command) { modifiers |= UInt32(cmdKey) }
            if flags.contains(.control) { modifiers |= UInt32(controlKey) }
            if flags.contains(.option) { modifiers |= UInt32(optionKey) }
            if flags.contains(.shift) { modifiers |= UInt32(shiftKey) }
            guard let action = ShortcutAction.allCases.first(where: {
                let binding = ShortcutBinding.load($0)
                return binding.keyCode == UInt32(event.keyCode) && binding.modifiers == modifiers
            }) else { return event }
            self.onAction?(action)
            return nil
        }
        recordingObserver = NotificationCenter.default.addObserver(forName: .shortcutRecordingChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.register() }
        }
        register()
    }
    func register() {
        refs.forEach { UnregisterEventHotKey($0) }; refs.removeAll(); errors.removeAll()
        guard !Self.isRecordingShortcut else { return }
        for (index, action) in ShortcutAction.allCases.enumerated() {
            let binding = ShortcutBinding.load(action)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(binding.keyCode, binding.modifiers, EventHotKeyID(signature: 0x534E4150, id: UInt32(index + 1)), GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref { refs.append(ref) } else { errors.append("\(action.title)：\(binding.display) 已被占用（\(status)）") }
        }
        UserDefaults.standard.set(errors.joined(separator: "\n"), forKey: "shortcutErrors")
    }
    deinit { if let recordingObserver { NotificationCenter.default.removeObserver(recordingObserver) }; if let localMonitor { NSEvent.removeMonitor(localMonitor) }; refs.forEach { UnregisterEventHotKey($0) }; if let handler { RemoveEventHandler(handler) } }
}
