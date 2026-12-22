import SwiftUI

struct CapturePreferences: View {
    let onCommand: (WorkbenchCommand) -> Void
    @AppStorage("captureCursor") private var cursor = false
    @AppStorage("captureCrosshair") private var crosshair = true
    @AppStorage("detectWindows") private var detect = true
    @AppStorage("hideCaptureHints") private var hideHints = false
    @AppStorage("advancedScrollPanel") private var advancedScroll = false
    @AppStorage("captureDelay") private var delay = 0
    @AppStorage("captureShadow") private var shadow = false
    @AppStorage("shadowSize") private var shadowSize = 18.0
    @AppStorage("captureRadius") private var radius = 0.0
    @AppStorage("darkFrame") private var darkFrame = false
    @AppStorage("framePadding") private var padding = 32.0
    @AppStorage("captureDoubleClick") private var doubleClick = CaptureOutput.copy.rawValue
    @AppStorage("saveOnCopy") private var saveOnCopy = false
    @AppStorage("standardResolution") private var standardResolution = false
    @AppStorage("exportSRGB") private var exportSRGB = false
    @AppStorage("doubleOptionOpen") private var optionOpen = false
    @AppStorage("captureOpenApp") private var openApp = ""
    @AppStorage("delayVoice") private var delayVoice = false
    @AppStorage("delaySound") private var delaySound = false
    @AppStorage("frameKind") private var frameKind = "window"
    @AppStorage("shadowColor") private var shadowColor = "000000"
    @AppStorage("captureSound") private var sound = false
    @AppStorage("copyOnSave") private var copyOnSave = false
    @AppStorage("captureFormat") private var format = "png"
    @AppStorage("jpegQuality") private var quality = 0.94
    @AppStorage("saveDirectory") private var directory = ""
    @AppStorage("copyAfterCapture") private var copyAfterCapture = false
    @AppStorage("historyEnabled") private var history = false
    @AppStorage("shortcutErrors") private var shortcutErrors = ""
    @AppStorage("presetWidth") private var presetWidth = 400
    @AppStorage("presetHeight") private var presetHeight = 300
    @State private var tab = "偏好设置"
    @State private var revision = UUID()

    var body: some View {
        VStack(spacing: 0) {
            Picker("截图选项", selection: $tab) {
                ForEach(["偏好设置", "带壳截图", "保存 & 动作"], id: \.self) { Text($0) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize().zIndex(1)
            ScrollView {
                VStack(alignment: .leading, spacing: 17) {
                    switch tab {
                    case "偏好设置": preferences
                    case "带壳截图": frameOptions
                    default: saveOptions
                    }
                }.frame(maxWidth: 720, alignment: .leading).padding(.horizontal, 42).padding(.top, 43).padding(.bottom, 26)
                    .frame(maxWidth: .infinity)
            }.background(Color.primary.opacity(0.022)).overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.primary.opacity(0.1)))
                .padding(.top, -11)
        }.padding(.top, 34).padding(.bottom, 36).padding(.horizontal, 3)
            .onReceive(NotificationCenter.default.publisher(for: .shortcutsChanged)) { _ in revision = UUID() }
    }

    @ViewBuilder private var preferences: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("截图模式").frame(maxWidth: .infinity, alignment: .leading)
                Divider().frame(height: 16)
                Text("快捷键").frame(width: 132, alignment: .leading)
                Divider().frame(height: 16)
                Text("偏好设置").frame(width: 174, alignment: .leading)
            }.font(.system(size: 11, weight: .semibold)).padding(.horizontal, 18).frame(height: 28).background(Color.primary.opacity(0.09))
            VStack(spacing: 0) {
                ForEach(ShortcutAction.captureModes, id: \.self) { action in
                    HStack(spacing: 17) {
                        Text(action.title).frame(maxWidth: .infinity, alignment: .leading)
                        ShortcutRecorder(action: action).frame(width: 140, height: 23)
                        HStack(spacing: 5) {
                            if action == .preset {
                                dimension("宽度", $presetWidth); Text("×"); dimension("高度", $presetHeight)
                            } else if action == .screen {
                                Picker("截图延时", selection: $delay) {
                                    ForEach([0, 3, 5, 10], id: \.self) { Text($0 == 0 ? "无延时" : "延时\($0)秒") }
                                }.labelsHidden().frame(width: 105).help("此延时适用于所有截图模式")
                            } else if action == .scrolling {
                                Button("图片拼接…") { onCommand(.stitch) }.frame(width: 105)
                            } else if action == .framed {
                                Button("外观设置") { tab = "带壳截图" }.frame(width: 105)
                            } else if action == .region {
                                Button("试用示例") { onCommand(.demoSelection) }.frame(width: 105).help("用示例图体验框选和标注，无需屏幕录制权限")
                            } else {
                                Text(detail(action)).foregroundStyle(.secondary).frame(width: 105)
                            }
                            Button("开始") { onCommand(.shortcut(action)) }.accessibilityLabel("开始" + action.title)
                        }.controlSize(.small).font(.system(size: 11)).frame(width: 174)
                    }.frame(height: 27).padding(.horizontal, 18)
                }
            }.padding(.vertical, 8).id(revision)
        }.clipShape(RoundedRectangle(cornerRadius: 15)).overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Color.primary.opacity(0.13)))
        if !shortcutErrors.isEmpty { Text(shortcutErrors).font(.caption).foregroundStyle(.red) }
        HStack {
            Text("效果").bold(); Spacer()
            Button("重置") {
                cursor = false; crosshair = true; detect = true; hideHints = false
                shadow = false; shadowSize = 18; radius = 0; shadowColor = "000000"
            }.controlSize(.small)
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack { Toggle("截图时截取光标", isOn: $cursor).frame(width: 214, alignment: .leading); Toggle("自动识别光标下的窗口", isOn: $detect) }
            Toggle("显示截图光标辅助十字线", isOn: $crosshair)
            Toggle("长截图使用高级面板（手动调整拼接位置）", isOn: $advancedScroll)
            Text(advancedScroll ? "长截图会显示采样间隔、重叠及固定头尾设置。" : "长截图：框选后直接向下滚动，按回车复制。普通截图框选后按 S 也能开始。")
                .font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
            Toggle("截图时关闭屏幕左下角提示", isOn: $hideHints)
            HStack {
                Toggle("添加阴影", isOn: $shadow).frame(width: 150, alignment: .leading)
                slider("阴影大小", value: $shadowSize, max: 50).disabled(!shadow)
                ColorPicker("阴影颜色", selection: Binding(get: { Color(nsColor: CaptureEffects.color(shadowColor)) }, set: {
                    shadowColor = String(ColorCode(NSColor($0), space: .sRGB).hex.dropFirst())
                }), supportsOpacity: false).labelsHidden().disabled(!shadow)
            }
            HStack {
                Text("增加圆角").frame(width: 150, alignment: .leading)
                slider("默认圆角大小", value: $radius, max: 50)
            }
            Text("圆角和阴影仅用于区域截图，OCR 和滚动长截图保留原始画面。").font(.caption).foregroundStyle(.secondary)
        }.toggleStyle(.checkbox)
    }
    private func slider(_ label: String, value: Binding<Double>, max: Double) -> some View {
        HStack {
            Text(label + "：").frame(width: 94, alignment: .trailing)
            Slider(value: value, in: 0...max, step: 1).frame(width: 144).accessibilityLabel(label)
            Text("\(Int(value.wrappedValue)) pt").monospacedDigit().frame(width: 48, alignment: .trailing)
        }
    }
    private func dimension(_ label: String, _ value: Binding<Int>) -> some View {
        TextField(label, value: value, format: .number.grouping(.never)).frame(width: 43).multilineTextAlignment(.center)
            .onChange(of: value.wrappedValue) { _, next in value.wrappedValue = min(16384, max(2, next)) }
    }
    private func detail(_ action: ShortcutAction) -> String {
        switch action {
        case .quick: return "松开即复制"
        case .lastRegion: return "沿用位置和尺寸"
        case .cursorWindow: return "独立截取窗口"
        case .window: return "从列表中选取"
        default: return ""
        }
    }
    @ViewBuilder private var frameOptions: some View {
        Text("带壳截图").bold()
        Picker("样式", selection: $frameKind) {
            Text("窗口").tag("window"); Text("笔记本").tag("laptop"); Text("桌面显示器").tag("desktop")
        }.pickerStyle(.segmented)
        let effects = CaptureEffects(framed: true)
        if let preview = try? effects.apply(to: AppCoordinator.demoImage()) {
            Image(nsImage: preview).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 520, maxHeight: 321)
                .frame(maxWidth: .infinity)
        }
        Toggle("深色外壳", isOn: $darkFrame)
        slider("背景边距", value: $padding, max: 80)
        HStack {
            Button("区域带壳截图") { onCommand(.shortcut(.framed)) }.buttonStyle(.borderedProminent)
            Button("全屏带壳截图") { onCommand(.framedScreen) }
        }
    }
    @ViewBuilder private var saveOptions: some View {
        Text("保存").bold()
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 15) {
            GridRow {
                Text("图片保存路径：")
                HStack {
                    Text(directory.isEmpty ? "每次选择" : directory).lineLimit(1).truncationMode(.middle).help(directory)
                    Button("选择…") {
                        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
                        if panel.runModal() == .OK, let url = panel.url { directory = url.path }
                    }
                }
            }
            GridRow {
                Text("图片保存格式：")
                Picker("图片保存格式", selection: $format) { Text("PNG").tag("png"); Text("JPEG").tag("jpg"); Text("TIFF").tag("tiff") }.labelsHidden().frame(width: 132)
            }
            GridRow {
                Text("文件分辨率：")
                Picker("文件分辨率", selection: $standardResolution) {
                    Text("高清 · 原始像素").tag(false); Text("标清 · 1×").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            GridRow {
                Text("JPEG 质量：")
                Picker("JPEG 图片质量", selection: $quality) {
                    Text("原画").tag(1.0); Text("高清").tag(0.94); Text("标准").tag(0.8); Text("小文件").tag(0.6)
                }.labelsHidden().disabled(format != "jpg").frame(width: 132)
            }
        }
        Toggle("保存至文件时同时保存至剪贴板", isOn: $copyOnSave)
        Toggle("复制区域截图时同时保存到文件（未选目录时存到图片文件夹）", isOn: $saveOnCopy)
        Toggle("导出文件转换至 sRGB", isOn: $exportSRGB)
        HStack { Toggle("截图时播放声效", isOn: $sound); Toggle("倒计时提示音", isOn: $delaySound).disabled(delayVoice); Toggle("语音倒计时", isOn: $delayVoice) }
        Toggle("保存本地截图历史（最多 100 张）", isOn: $history)
        Divider()
        Text("连贯动作").bold()
        Picker("在选区空白处双击鼠标左键触发", selection: $doubleClick) {
            ForEach(CaptureOutput.allCases.filter { $0 != .scrolling && $0 != .translate }, id: \.rawValue) { Text($0.rawValue).tag($0.rawValue) }
        }.fixedSize()
        Toggle("框选后双击 Option 保存并打开", isOn: $optionOpen)
        HStack {
            Text("打开方式：" + (openApp.isEmpty ? "预览" : openApp == "finder" ? "访达" : URL(fileURLWithPath: openApp).lastPathComponent))
            Button("预览") { openApp = "" }; Button("访达") { openApp = "finder" }
            Button("选择应用…") {
                let panel = NSOpenPanel(); panel.allowedContentTypes = [.applicationBundle]
                panel.directoryURL = URL(fileURLWithPath: "/Applications")
                if panel.runModal() == .OK, let url = panel.url { openApp = url.path }
            }
        }
        Toggle("进入独立编辑器时自动复制图片", isOn: $copyAfterCapture)
        Button("查看截图历史…") { onCommand(.history) }
    }
}
