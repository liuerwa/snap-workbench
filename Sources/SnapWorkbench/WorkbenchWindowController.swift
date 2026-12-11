import AppKit
import SwiftUI
import ServiceManagement

enum WorkbenchSection: String, CaseIterable, Identifiable {
    case capture, annotation, pins, color, recording, ocr, history, general, guide
    var id: Self { self }
    var title: String {
        switch self {
        case .capture: return "截图"
        case .annotation: return "标注"
        case .pins: return "贴图"
        case .color: return "取色"
        case .recording: return "录屏"
        case .ocr: return "文字识别"
        case .history: return "截图历史"
        case .general: return "通用设置"
        case .guide: return "使用指南"
        }
    }
    var symbol: String {
        switch self {
        case .capture: return "photo.on.rectangle"
        case .annotation: return "cursorarrow.and.square.on.square.dashed"
        case .pins: return "pin.fill"
        case .color: return "eyedropper"
        case .recording: return "video.fill"
        case .ocr: return "text.viewfinder"
        case .history: return "clock.arrow.circlepath"
        case .general: return "gearshape.fill"
        case .guide: return "book.closed.fill"
        }
    }
    var color: Color {
        switch self {
        case .capture: return .teal
        case .annotation: return .purple
        case .pins: return .green
        case .color: return .orange
        case .recording: return .pink
        case .ocr: return .indigo
        case .history: return .blue
        case .general: return .gray
        case .guide: return .brown
        }
    }
}

enum WorkbenchCommand {
    case shortcut(ShortcutAction), openImage, clipboard, sample, stitch, history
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = "SnapWorkbench"; window.titleVisibility = .hidden
        window.minSize = NSSize(width: 960, height: 680)
        window.isReleasedWhenClosed = false
        SnapTheme.configure(window)
        window.contentView = NSHostingView(rootView: WorkbenchView(navigation: navigation) { [weak window] command in
            if case .shortcut(let action) = command, action != .recording { window?.orderOut(nil) }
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
    @AppStorage("captureCursor") private var captureCursor = false
    @AppStorage("copyAfterCapture") private var copyAfterCapture = false
    @AppStorage("historyEnabled") private var historyEnabled = false
    @AppStorage("captureDelay") private var captureDelay = 0
    @AppStorage("shortcutErrors") private var shortcutErrors = ""
    @AppStorage("appearanceMode") private var appearanceMode = "system"
    @State private var captureTab = "偏好设置"
    @State private var shortcutRevision = UUID()
    @State private var startupError = ""
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                pageHeader
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) { content }
                        .padding(.horizontal, 36).padding(.top, 28).padding(.bottom, 32)
                        .frame(maxWidth: 940, alignment: .leading).frame(maxWidth: .infinity)
                }.id(navigation.section)
                HStack(spacing: 6) {
                    Image(systemName: "lock.shield")
                    Text("在本机处理 · 随时从菜单栏唤起")
                    Spacer()
                    Text("SNAP WORKBENCH").font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1.5)
                }.font(.system(size: 11)).foregroundStyle(.tertiary).padding(.horizontal, 36).padding(.vertical, 14)
            }.background(SnapTheme.canvas)
        }
        .tint(SnapTheme.accent)
        .groupBoxStyle(SnapGroupBoxStyle())
        .onReceive(NotificationCenter.default.publisher(for: .shortcutsChanged)) { _ in shortcutRevision = UUID() }
        .onChange(of: navigation.section) { _, _ in
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .onChange(of: appearanceMode) { _, _ in SnapTheme.applyAppearance() }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18).fill(LinearGradient(colors: [Color.teal, Color.cyan.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    Image(systemName: "viewfinder").font(.system(size: 32, weight: .medium)).foregroundStyle(.white)
                }.frame(width: 60, height: 60).shadow(color: .teal.opacity(0.15), radius: 10, y: 5)
                Text("SnapWorkbench").font(.system(size: 19, weight: .semibold))
                HStack(spacing: 7) {
                    Text(AppUpdates.versionLabel)
                    Text("本地工作台").foregroundStyle(.tertiary)
                }.font(.system(size: 11)).foregroundStyle(.secondary)
            }.padding(.horizontal, 24).padding(.top, 44).padding(.bottom, 22)
            ScrollView {
                VStack(spacing: 5) {
                    ForEach(WorkbenchSection.allCases) { section in
                        if section == .general { Divider().padding(.vertical, 8).padding(.horizontal, 10) }
                        Button { navigation.section = section } label: {
                            HStack(spacing: 12) {
                                Image(systemName: section.symbol).font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.white).frame(width: 27, height: 27)
                                    .background(section.color.gradient, in: RoundedRectangle(cornerRadius: 7))
                                Text(section.title).font(.system(size: 14, weight: navigation.section == section ? .semibold : .regular))
                                Spacer()
                                if navigation.section == section { Circle().fill(SnapTheme.accent).frame(width: 5, height: 5) }
                            }.padding(.horizontal, 12).padding(.vertical, 7).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .background(navigation.section == section ? SnapTheme.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 10))
                            .accessibilityAddTraits(navigation.section == section ? .isSelected : [])
                    }
                }.padding(.horizontal, 12)
            }
            Spacer(minLength: 10)
            HStack(spacing: 6) { Circle().fill(SnapTheme.accent).frame(width: 6, height: 6); Text("让截图更顺手") }
                .font(.system(size: 11)).foregroundStyle(.secondary).padding(24)
        }.frame(width: 220).background(SidebarMaterial())
    }

    private var pageHeader: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 5) {
                Text(navigation.section.title).font(.system(size: 25, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer()
            if navigation.section == .capture {
                Button { onCommand(.shortcut(.region)) } label: { Label("开始截图", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).controlSize(.large)
            }
        }.padding(.horizontal, 36).padding(.top, 44).padding(.bottom, 24)
        .overlay(alignment: .bottom) { Divider().opacity(0.7) }
    }

    private var subtitle: String {
        switch navigation.section {
        case .capture: return "选择截图方式，设置属于你的操作习惯。"
        case .annotation: return "让重点更清楚，让信息更易读。"
        case .pins: return "把需要参考的图片，留在手边。"
        case .color: return "从屏幕上的任意位置获取颜色。"
        case .recording: return "记录屏幕与声音，完成后直接裁剪。"
        case .ocr: return "把图片里的中英文，变成可编辑文字。"
        case .history: return "回看最近的截图，接着编辑。"
        case .general: return "外观、启动方式与系统权限。"
        case .guide: return "从一次截图开始，认识你的工作台。"
        }
    }

    @ViewBuilder private var content: some View {
        switch navigation.section {
        case .capture: captureContent
        case .annotation: annotationContent
        case .pins: pinsContent
        case .color: colorContent
        case .recording: recordingContent
        case .ocr: ocrContent
        case .history: historyContent
        case .general: generalContent
        case .guide: guideContent
        }
    }

    private var captureContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            Picker("截图选项", selection: $captureTab) {
                Text("偏好设置").tag("偏好设置"); Text("长截图与拼接").tag("长截图与拼接"); Text("保存与动作").tag("保存与动作")
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 390).frame(maxWidth: .infinity)
            if captureTab == "偏好设置" {
                shortcutTable([.region, .window, .screen, .lastRegion])
                if !shortcutErrors.isEmpty { Text(shortcutErrors).font(.caption).foregroundStyle(.red) }
                GroupBox("截图选项") {
                    VStack(spacing: 16) {
                        settingsRow("截图时包含鼠标指针", detail: "在截图中保留鼠标所在位置。") { Toggle("截图时包含鼠标指针", isOn: $captureCursor).labelsHidden().toggleStyle(.switch) }
                        Divider()
                        settingsRow("截图延时", detail: "为展开菜单、切换窗口预留时间。") {
                            Picker("截图延时", selection: $captureDelay) { Text("无延时").tag(0); Text("3 秒").tag(3); Text("5 秒").tag(5); Text("10 秒").tag(10) }.labelsHidden().frame(width: 115)
                        }
                    }
                }
                note("选区后进入标注编辑器；按 Esc 可以取消选区。", symbol: "cursorarrow.motionlines")
            } else if captureTab == "长截图与拼接" {
                shortcutTable([.scrolling])
                GroupBox("滚动长截图") {
                    Text("选择固定区域，向下滚动页面，再采集下一屏。匹配重叠内容后自动拼接，遇到重复或不明确的画面会给出提示。")
                        .foregroundStyle(.secondary).lineSpacing(5)
                    HStack { actionButton("开始长截图", symbol: "rectangle.portrait.on.rectangle.portrait", command: .shortcut(.scrolling)); actionButton("手动拼接图片…", symbol: "square.stack", command: .stitch) }
                }
                note("已有图片可以直接手动拼接，无需屏幕录制权限。", symbol: "photo.stack")
            } else {
                GroupBox("截图完成后") {
                    VStack(spacing: 18) {
                        settingsRow("自动复制图片", detail: "打开编辑器的同时，将原截图复制到剪贴板。") { Toggle("自动复制图片", isOn: $copyAfterCapture).labelsHidden().toggleStyle(.switch) }
                        Divider()
                        settingsRow("保存本地截图历史", detail: "最多保留最近 100 张截图，可随时清空。") { Toggle("保存本地截图历史", isOn: $historyEnabled).labelsHidden().toggleStyle(.switch) }
                    }
                }
                GroupBox("导出与继续处理") {
                    Text("编辑器支持复制、导出 PNG / JPEG、贴图和文字识别。导出时可选择保存位置。")
                        .foregroundStyle(.secondary).lineSpacing(5)
                    actionButton("查看截图历史", symbol: "clock.arrow.circlepath", command: .history)
                }
            }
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
                Text("从截图、本地文件或剪贴板开始，在独立编辑器中完成标注。功能入口随画布排列，导出保留原始分辨率。")
                    .foregroundStyle(.secondary).lineSpacing(5)
                HStack { actionButton("打开图片…", symbol: "folder", command: .openImage); actionButton("剪贴板图片", symbol: "clipboard", command: .clipboard); actionButton("试试标注", symbol: "sparkles", command: .sample) }
            }
            GroupBox("标注工具") {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 20) {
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
                Divider(); instruction("scissors", "预览与裁剪", "录制完成后预览，按时间范围裁剪并导出 MOV 或 MP4。")
            }
            note("首次使用需在系统设置中允许屏幕录制；麦克风仅在开启录音时需要。", symbol: "lock.shield")
        }
    }
    private var ocrContent: some View {
        VStack(alignment: .leading, spacing: 24) {
            GroupBox("图片转文字") {
                Text("使用本机文字识别，支持中文与英文。识别结果可编辑、复制或保存为文本。")
                    .foregroundStyle(.secondary).lineSpacing(5)
                HStack { actionButton("选择图片识别…", symbol: "photo", command: .ocrImage); actionButton("识别剪贴板图片", symbol: "text.viewfinder", command: .ocrClipboard) }
            }
            GroupBox("截图后识别") {
                instruction("viewfinder", "先截图，再识别", "截图进入编辑器后，点击“文字识别”即可识别当前图片。")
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
                settingsRow("自动检查新版本", detail: "定期检查；安装更新需要重启应用。") {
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
                instruction("1.circle", "选择画面", "从侧栏“截图”开始，或使用全局快捷键。拖动选区，按 Esc 取消。")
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
