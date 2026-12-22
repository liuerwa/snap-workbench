import AppKit
import SwiftUI
import ServiceManagement

enum WorkbenchSection: String, CaseIterable, Identifiable {
    case capture, annotation, pins, color, recording, audio, ocr, translate, history, general, guide
    var id: Self { self }
    var title: String {
        switch self {
        case .capture: return "截图"
        case .annotation: return "标注"
        case .pins: return "贴图"
        case .color: return "取色"
        case .recording: return "录屏"
        case .audio: return "录音"
        case .translate: return "截图翻译"
        case .ocr: return "OCR"
        case .history: return "截图历史"
        case .general: return "通用设置"
        case .guide: return "学习教程"
        }
    }
    var symbol: String {
        switch self {
        case .capture: return "photo.on.rectangle"
        case .annotation: return "cursorarrow.and.square.on.square.dashed"
        case .pins: return "pin.fill"
        case .color: return "eyedropper"
        case .recording: return "video.fill"
        case .audio: return "mic.fill"
        case .translate: return "character.bubble"
        case .ocr: return "text.viewfinder"
        case .history: return "clock.arrow.circlepath"
        case .general: return "gearshape.fill"
        case .guide: return "book.closed.fill"
        }
    }
    var color: Color {
        switch self {
        case .capture: return .green
        case .annotation: return .purple
        case .pins: return .green
        case .color: return .orange
        case .recording: return .pink
        case .audio: return .red
        case .translate: return .cyan
        case .ocr: return .pink
        case .history: return .blue
        case .general: return .blue
        case .guide: return .purple
        }
    }
}

enum WorkbenchCommand {
    case shortcut(ShortcutAction), openImage, clipboard, sample, demoSelection, framedScreen, stitch, history
    case pinClipboard, unlockPins, closePins, ocrImage, ocrClipboard
}

@MainActor
private final class WorkbenchNavigation: ObservableObject {
    @Published var section: WorkbenchSection = .capture
}

@MainActor
final class WorkbenchWindowController: NSWindowController, NSWindowDelegate {
    private let navigation = WorkbenchNavigation()
    init(onCommand: @escaping (WorkbenchCommand) -> Void) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "SnapWorkbench"; window.titleVisibility = .hidden
        window.minSize = NSSize(width: 860, height: 600)
        window.isReleasedWhenClosed = false
        SnapTheme.configure(window)
        window.contentView = NSHostingView(rootView: WorkbenchView(navigation: navigation) { [weak window] command in
            if case .shortcut(let action) = command, action != .recording, action != .audio { window?.orderOut(nil) }
            onCommand(command)
        })
        window.center()
        super.init(window: window)
        window.delegate = self
    }
    required init?(coder: NSCoder) { nil }
    func select(_ section: WorkbenchSection) { finishShortcutRecording(); navigation.section = section }
    func windowDidResignKey(_ notification: Notification) { finishShortcutRecording() }
    func windowWillClose(_ notification: Notification) { finishShortcutRecording() }
    private func finishShortcutRecording() {
        window?.makeFirstResponder(nil)
        HotkeyManager.isRecordingShortcut = false
        NotificationCenter.default.post(name: .shortcutRecordingChanged, object: nil)
    }
}

private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView(); view.material = .sidebar; view.blendingMode = .behindWindow; view.state = .active
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct WorkbenchView: View {
    @ObservedObject var navigation: WorkbenchNavigation
    @ObservedObject private var updates = AppUpdates.shared
    let onCommand: (WorkbenchCommand) -> Void
    @AppStorage("pinHistoryEnabled") private var pinHistory = false
    @AppStorage("pinNoShadow") private var pinNoShadow = false
    @AppStorage("pinBorder") private var pinBorder = false
    @AppStorage("pinRadius") private var pinRadius = 0.0
    @AppStorage("pinLocalSpace") private var pinLocalSpace = false
    @AppStorage("skipQR") private var skipQR = false
    @AppStorage("continuousOCR") private var continuousOCR = false
    @AppStorage("ocrJoinLines") private var joinLines = false
    @AppStorage("historyEnabled") private var historyEnabled = false
    @AppStorage("shortcutErrors") private var shortcutErrors = ""
    @AppStorage("appearanceMode") private var appearanceMode = "system"
    @State private var shortcutRevision = UUID()
    @State private var startupError = ""
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            if navigation.section == .capture {
                CapturePreferences(onCommand: onCommand)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        Text(navigation.section.title).font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity)
                        content
                    }.padding(.horizontal, 38).padding(.top, 38).padding(.bottom, 32)
                        .frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity)
                }.id(navigation.section)
            }
        }.ignoresSafeArea(.container, edges: .top)
        .tint(.blue)
        .groupBoxStyle(SnapGroupBoxStyle())
        .onReceive(NotificationCenter.default.publisher(for: .shortcutsChanged)) { _ in shortcutRevision = UUID() }
        .onChange(of: navigation.section) { _, _ in
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .onChange(of: appearanceMode) { _, _ in SnapTheme.applyAppearance() }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 68, height: 68).padding(.top, 78)
            Text("SnapWorkbench: " + AppUpdates.versionLabel).font(.system(size: 12)).padding(.top, 7).lineLimit(1).minimumScaleFactor(0.85)
            Button("检查更新…") { updates.checkForUpdates() }.buttonStyle(.link).disabled(!updates.canCheckForUpdates)
                .font(.system(size: 12)).padding(.top, 6).padding(.bottom, 38)
            ScrollView {
                VStack(spacing: 5) {
                    ForEach(WorkbenchSection.allCases) { section in
                        let selected = navigation.section == section
                        Button { navigation.section = section } label: {
                            HStack(spacing: 9) {
                                Image(systemName: section.symbol).font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white).frame(width: 20, height: 20)
                                    .background(section.color.gradient, in: RoundedRectangle(cornerRadius: 5))
                                Text(section.title).foregroundStyle(selected ? Color.white : .primary)
                                Spacer()
                            }.padding(.horizontal, 17).frame(height: 29).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .background(selected ? Color.blue : .clear, in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(.horizontal, 7)
            }
            Button("开始截图") { onCommand(.shortcut(.region)) }.buttonStyle(.link).padding(.vertical, 22)
        }.frame(width: 196).background(SidebarMaterial())
    }

    @ViewBuilder private var content: some View {
        switch navigation.section {
        case .capture: EmptyView()
        case .annotation: annotationContent
        case .pins: pinsContent
        case .color: colorContent
        case .recording: recordingContent
        case .audio:
            shortcutTable([.audio])
            GroupBox("独立录音") {
                instruction("mic", "独立录音", "选择保存文件夹后开始，支持暂停和继续。停止或关闭录音窗口时保存为 M4A。")
                Divider(); instruction("speaker.wave.2", "系统声音", "可选择麦克风或系统内部声音。系统录音需要屏幕与系统音频权限，仅写入音频文件。")
            }
        case .translate:
            if #available(macOS 14.4, *) { shortcutTable([.translate]) }
            GroupBox("截图翻译") {
                instruction("character.bubble", "识别后翻译", "框选后使用本地 OCR 提取文字，并打开 macOS 翻译面板。也可以先在 OCR 结果中修正文字，再点翻译。")
                Divider(); instruction("globe", "语言支持", "需要 macOS 14.4 或更高版本。可用语种和语言包下载由系统管理。")
            }
        case .ocr: ocrContent
        case .history: historyContent
        case .general: generalContent
        case .guide: guideContent
        }
    }

    private func shortcutTable(_ actions: [ShortcutAction]) -> some View {
        VStack(spacing: 0) {
            HStack { Text("操作方式").frame(maxWidth: .infinity, alignment: .leading); Text("快捷键").frame(width: 170); Text("动作").frame(width: 68) }
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 20).padding(.vertical, 14).background(.primary.opacity(0.025))
            Divider()
            VStack(spacing: 0) {
                ForEach(actions, id: \.self) { action in
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(action.title).font(.system(size: 13, weight: .medium))
                            Text(actionDetail(action)).font(.system(size: 11)).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        ShortcutRecorder(action: action).frame(width: 170, height: 30)
                        Button("开始") { onCommand(.shortcut(action)) }.frame(width: 68)
                    }.padding(.horizontal, 20).padding(.vertical, 14)
                    if action != actions.last { Divider().padding(.leading, 20) }
                }
            }.id(shortcutRevision)
        }.background(SnapTheme.surface.opacity(0.65), in: RoundedRectangle(cornerRadius: 15))
            .clipShape(RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(SnapTheme.border, lineWidth: 1))
    }

    private func actionDetail(_ action: ShortcutAction) -> String {
        switch action {
        case .quick, .cursorWindow, .preset, .framed: return action.title
        case .audio: return "打开录音控制窗口"
        case .translate: return "框选并使用系统翻译"
        case .ocr: return "框选后直接识别中英文"
        case .pinLibrary: return "重新贴出已保存的图片"
        case .togglePins: return "不关闭窗口，快速隐藏或显示"
        case .pinClipboard: return "将剪贴板图片悬浮置顶"
        case .region: return "拖动框选需要的区域"
        case .window: return "从窗口列表中选择目标"
        case .screen: return "截取鼠标所在的屏幕"
        case .lastRegion: return "沿用上一次选区的位置与尺寸"
        case .scrolling: return "逐屏采集并拼接向下滚动的内容"
        case .recording: return "设置屏幕、窗口、声音和画质"
        case .color: return "采样并复制 HEX 色值"
        }
    }

    private var annotationContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            GroupBox("打开一张图片") {
                Text("标准截图可以直接在选区内标注。已有图片可用独立编辑器打开，导出保留原始分辨率。")
                    .foregroundStyle(.secondary).lineSpacing(5)
                HStack { actionButton("打开图片…", symbol: "folder", command: .openImage); actionButton("剪贴板图片", symbol: "clipboard", command: .clipboard); actionButton("试试标注", symbol: "sparkles", command: .sample) }
            }
            AnnotationPreferences()
            GroupBox("标注工具") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 20) {
                    tool("highlighter", "高亮与聚光灯", "突出局部内容")
                    tool("plus.magnifyingglass", "放大镜与直线", "局部放大，实线或虚线")
                    tool("rectangle", "矩形与椭圆", "框选关键内容")
                    tool("arrow.up.right", "箭头与画笔", "指示方向，自由绘制")
                    tool("textformat", "文字与编号", "补充说明，整理步骤")
                    tool("square.grid.3x3.fill", "马赛克与遮盖", "处理需要隐藏的内容")
                }
            }
            note("⌘Z 撤销 · ⇧⌘Z 重做 · 选择工具可移动已有标注。", symbol: "arrow.uturn.backward")
        }
    }
    private var pinsContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            shortcutTable([.pinClipboard, .pinLibrary, .togglePins])
            GroupBox("新贴图的默认设置") {
                Toggle("保存到本机贴图库（最近 100 张）", isOn: $pinHistory)
                Toggle("仅在当前桌面显示", isOn: $pinLocalSpace)
                HStack { Toggle("蓝色边框", isOn: $pinBorder); Toggle("关闭阴影", isOn: $pinNoShadow) }
                HStack { Text("圆角"); Slider(value: $pinRadius, in: 0...40, step: 1); Text("\(Int(pinRadius)) pt") }
            }
            GroupBox("屏幕贴图") {
                Text("在编辑器中点击“贴图”，将当前图片悬浮在其他窗口上方。也可以直接贴出剪贴板中的图片。")
                    .foregroundStyle(.secondary).lineSpacing(5)
                actionButton("贴出剪贴板图片", symbol: "pin", command: .pinClipboard)
            }
            GroupBox("交互方式") {
                instruction("hand.draw", "拖动移动", "拖动图片，把参考内容放到合适的位置。")
                Divider(); instruction("plus.magnifyingglass", "滚动缩放", "滚轮调整大小，右键菜单调整透明度。")
                Divider(); instruction("lock", "锁定与穿透", "右键锁定或启用鼠标穿透，需要时可恢复全部贴图交互。")
                HStack { actionButton("恢复全部交互", symbol: "lock.open", command: .unlockPins); actionButton("关闭全部贴图", symbol: "xmark.rectangle", command: .closePins) }
            }
        }
    }
    private var colorContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            shortcutTable([.color])
            ColorPreferences()
            GroupBox("颜色结果") {
                instruction("eyedropper.halffull", "屏幕任意位置取色", "移动系统取色器，点击选取颜色；按 Esc 取消。")
                Divider(); instruction("number", "HEX 与 RGB", "取色后查看颜色预览、HEX 和 RGB 数值，一键复制 HEX。")
            }
        }
    }
    private var recordingContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            shortcutTable([.recording])
            GroupBox("录制与剪辑") {
                instruction("display", "选择录制内容", "支持屏幕、窗口或单块屏幕内的自定义区域。")
                Divider(); instruction("waveform", "设置声音与画质", "可选系统声音、麦克风、帧率与画质。开始前在录屏窗口确认配置。")
                Divider(); instruction("scissors", "预览与裁剪", "录制完成后预览，按时间范围裁剪并导出 MOV、MP4 或 GIF。")
            }
            note("首次使用需在系统设置中允许屏幕录制；麦克风仅在开启录音时需要。", symbol: "lock.shield")
        }
    }
    private var ocrContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            shortcutTable([.ocr])
            GroupBox("识别偏好") {
                Toggle("优先识别二维码（仅显示内容，不打开链接）", isOn: Binding(get: { !skipQR }, set: { skipQR = !$0 }))
                Toggle("连续识别：将多次识别结果追加到同一窗口", isOn: $continuousOCR)
                Toggle("自动去除文字换行", isOn: $joinLines)
            }
            GroupBox("图片转文字") {
                Text("使用本机文字识别，支持中文与英文。识别结果可编辑、复制或保存为文本。")
                    .foregroundStyle(.secondary).lineSpacing(5)
                HStack { actionButton("选择图片识别…", symbol: "photo", command: .ocrImage); actionButton("识别剪贴板图片", symbol: "text.viewfinder", command: .ocrClipboard) }
            }
            GroupBox("截图后识别") {
                instruction("viewfinder", "先截图，再识别", "框选后按 O 识别当前图片，或用截图 OCR 快捷键直接框选识别。")
                actionButton("开始区域截图", symbol: "plus.viewfinder", command: .shortcut(.region))
            }
        }
    }
    private var historyContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            GroupBox("本地历史") {
                settingsRow("保存截图历史", detail: "开启后记录后续截图，默认关闭。") { Toggle("保存截图历史", isOn: $historyEnabled).labelsHidden().toggleStyle(.switch) }
                Divider()
                Text("最多保留最近 100 张，保存在本机 Application Support。历史窗口支持重新打开与清空记录。关闭此选项不会删除已有历史。")
                    .foregroundStyle(.secondary).lineSpacing(5)
                actionButton("打开截图历史", symbol: "clock.arrow.circlepath", command: .history)
            }
        }
    }
    private var generalContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            GroupBox("外观与启动") {
                settingsRow("界面外观", detail: "选择浅色、深色，或跟随系统。") {
                    Picker("界面外观", selection: $appearanceMode) { Text("跟随系统").tag("system"); Text("浅色").tag("light"); Text("深色").tag("dark") }.labelsHidden().frame(width: 130)
                }
                Divider()
                settingsRow("登录时启动", detail: "启动后常驻菜单栏，随时使用。") { Toggle("登录时启动", isOn: $loginEnabled).labelsHidden().toggleStyle(.switch) }
                    .onChange(of: loginEnabled) { _, enabled in
                        do { if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }; startupError = "" }
                        catch { startupError = error.localizedDescription; loginEnabled = SMAppService.mainApp.status == .enabled }
                    }
                if !startupError.isEmpty { Text(startupError).font(.caption).foregroundStyle(.red) }
            }
            GroupBox("版本与更新") {
                settingsRow("SnapWorkbench \(AppUpdates.versionLabel)", detail: "从公开发布渠道获取更新，下载后校验签名。") {
                    Button("检查更新…") { updates.checkForUpdates() }.disabled(!updates.canCheckForUpdates)
                }
                Divider()
                settingsRow("自动检查新版本", detail: "私有仓库不支持匿名更新，请登录 GitHub 下载。") {
                    Toggle("自动检查新版本", isOn: Binding(get: { updates.automaticallyChecksForUpdates }, set: { updates.setAutomaticChecks($0) }))
                        .labelsHidden().toggleStyle(.switch)
                }
                if !updates.statusMessage.isEmpty { Text(updates.statusMessage).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                Button("打开下载与发布说明…") { updates.openDownloads() }
            }
            GroupBox("系统权限") {
                Text("截图和录屏需要屏幕录制权限。录制麦克风时需要麦克风权限；识别本地图片不需要屏幕权限。")
                    .foregroundStyle(.secondary).lineSpacing(5)
                HStack {
                    Button("屏幕录制权限设置…") { openPrivacy("Privacy_ScreenCapture") }
                    Button("麦克风权限设置…") { openPrivacy("Privacy_Microphone") }
                }
            }
            GroupBox("全局快捷键") {
                Text("点击快捷键框，按下包含 ⌘、⌃ 或 ⌥ 的组合键；按 Esc 取消。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(ShortcutAction.allCases, id: \.self) { action in
                    HStack { Text(action.title); Spacer(); ShortcutRecorder(action: action).frame(width: 180, height: 28) }
                }.id(shortcutRevision)
                Button("恢复默认快捷键") {
                    for action in ShortcutAction.allCases { UserDefaults.standard.removeObject(forKey: "shortcut.\(action.rawValue)") }
                    NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
                }
                if !shortcutErrors.isEmpty { Text(shortcutErrors).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
    }
    private var guideContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            GroupBox("三个步骤，完成一次截图") {
                instruction("1.circle", "选择画面", "从侧栏“截图”开始，或使用全局快捷键。拖动选区，单击选窗口，按 Esc 取消。")
                Divider(); instruction("2.circle", "标记重点", "用箭头、文字或框线补充说明，使用马赛克或遮盖处理敏感内容。")
                Divider(); instruction("3.circle", "带走结果", "复制到剪贴板、保存图片，或贴在屏幕上随时参考。")
                actionButton("打开示例体验", symbol: "sparkles", command: .sample)
            }
            GroupBox("随时找到 SnapWorkbench") {
                Text("关闭工作台后，应用仍在菜单栏运行。点击菜单栏的取景框图标即可截图、打开工作台或退出应用。")
                    .foregroundStyle(.secondary).lineSpacing(5)
            }
        }
    }

    private func settingsRow<Control: View>(_ title: String, detail: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 22) {
            VStack(alignment: .leading, spacing: 5) { Text(title).font(.system(size: 13, weight: .medium)); Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 12); control()
        }
    }
    private func actionButton(_ title: String, symbol: String, command: WorkbenchCommand) -> some View {
        Button { onCommand(command) } label: { Label(title, systemImage: symbol) }.controlSize(.large)
    }
    private func instruction(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 19)).foregroundStyle(SnapTheme.accent).frame(width: 28).padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) { Text(title).font(.system(size: 13, weight: .medium)); Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(4).fixedSize(horizontal: false, vertical: true) }
            Spacer(minLength: 0)
        }.padding(.vertical, 4)
    }
    private func tool(_ symbol: String, _ title: String, _ detail: String) -> some View { instruction(symbol, title, detail) }
    private func note(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(4)
    }
    private func openPrivacy(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") { NSWorkspace.shared.open(url) }
    }
}
