import AppKit
import Carbon

enum ShortcutAction: String, CaseIterable, Codable {
    case region, window, screen, scrolling, recording, color, lastRegion
    var title: String { switch self { case .region: return "区域截图"; case .window: return "窗口截图"; case .screen: return "全屏截图"; case .scrolling: return "滚动长截图"; case .recording: return "录屏与裁剪"; case .color: return "屏幕取色"; case .lastRegion: return "上次选区" } }
}

struct ShortcutBinding: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    var display: String
    static func defaults(for action: ShortcutAction) -> Self {
        let keys: [UInt32] = [18,19,20,21,23,22,26]
        let index = ShortcutAction.allCases.firstIndex(of: action)!
        return Self(keyCode: keys[index], modifiers: UInt32(controlKey | shiftKey), display: "⌃⇧\(index + 1)")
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
