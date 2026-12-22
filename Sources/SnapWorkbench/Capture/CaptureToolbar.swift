import AppKit
import SwiftUI

enum CaptureOutput: String, CaseIterable {
    case copy = "复制到剪贴板", open = "保存并用指定应用打开", save = "保存至文件", pin = "贴图", ocr = "文字识别", translate = "截图翻译", editor = "打开编辑器", scrolling = "长截图"

    static var doubleClick: Self {
        let action = Self(rawValue: UserDefaults.standard.string(forKey: "captureDoubleClick") ?? "")
        return action == .scrolling ? .copy : action ?? .copy
    }
}

extension AnnotationTool {
    var captureSymbol: String {
        switch self {
        case .line: return "line.diagonal"
        case .highlight: return "highlighter"
        case .spotlight: return "flashlight.on.fill"
        case .magnifier: return "plus.magnifyingglass"
        case .select: return "cursorarrow"
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.tip"
        case .text: return "textformat.size"
        case .number: return "1.circle"
        case .mosaic: return "square.grid.3x3.fill"
        case .redact: return "rectangle.fill"
        }
    }
}

@MainActor
final class CaptureTools: ObservableObject {
    @Published var tool: AnnotationTool = .select
    @Published var style = AnnotationStyle()
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var hasEdits = false
    var canScroll = true
    var select: (AnnotationTool) -> Void = { _ in }
    var changeStyle: (AnnotationStyle) -> Void = { _ in }
    var step: (Bool) -> Void = { _ in }
    var finish: (CaptureOutput?) -> Void = { _ in }

    func sync(_ document: AnnotationDocument) {
        canUndo = document.canUndo
        canRedo = document.canRedo
        hasEdits = !document.annotations.isEmpty
    }
}

struct CaptureToolbar: View {
    @ObservedObject var tools: CaptureTools
    let width: CGFloat
    @State private var hovering: String?
    private let colors: [(String, NSColor)] = [
        ("红", .systemRed), ("橙", .systemOrange), ("黄", .systemYellow), ("绿", .systemGreen),
        ("蓝", .systemBlue), ("紫", .systemPurple), ("白", .white), ("黑", .black)
    ]
    static let fullWidth: CGFloat = 810
    private var compact: Bool { width < Self.fullWidth }
    private let orderedTools = AnnotationTool.ordered(UserDefaults.standard.string(forKey: "annotationOrder") ?? "")
    private let keys = AnnotationTool.bindings(UserDefaults.standard.string(forKey: "annotationKeys") ?? "")

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            Group {
                if compact { VStack(spacing: 3) { drawing; actions } }
                else { HStack(spacing: 2) { drawing; separator; actions } }
            }.padding(5).background(panel)
            if tools.tool != .select {
                HStack(spacing: 7) {
                    if tools.tool == .mosaic {
                        icon("柔化马赛克", "drop.fill", active: tools.style.softMosaic) {
                            var style = tools.style; style.softMosaic.toggle(); tools.changeStyle(style)
                        }
                    }
                    if tools.tool == .spotlight {
                        ForEach([0.4, 0.7, 1.0], id: \.self) { opacity in
                            Button("\(Int(opacity * 100))%") {
                                var style = tools.style; style.opacity = opacity; tools.changeStyle(style)
                            }.foregroundStyle(tools.style.opacity == opacity ? Color.blue : .white)
                        }
                    }
                    if tools.tool == .line || tools.tool == .arrow {
                        let arrow = tools.tool == .arrow
                        icon(arrow ? "双向箭头" : "虚线", arrow ? "arrow.left.and.right" : "minus", active: arrow ? tools.style.doubleArrow : tools.style.dashed) {
                            var style = tools.style
                            if arrow { style.doubleArrow.toggle() } else { style.dashed.toggle() }
                            tools.changeStyle(style)
                        }
                    }
                    if tools.tool != .redact && tools.tool != .highlight && tools.tool != .spotlight {
                        ForEach(0..<3, id: \.self) { index in
                            Button { setWeight(index) } label: {
                                Circle().fill(.white).frame(width: CGFloat(4 + 3 * index))
                                    .frame(width: 21, height: 21).background(weight == index ? Color.blue : .clear, in: Circle())
                            }.help(["小", "中", "大"][index])
                        }
                    }
                    if tools.tool != .mosaic && tools.tool != .spotlight {
                        if tools.tool != .redact && tools.tool != .highlight { separator }
                        ForEach(colors, id: \.0) { name, color in
                            Button {
                                var style = tools.style; style.color = color; tools.changeStyle(style)
                            } label: {
                                Circle().fill(Color(nsColor: color)).frame(width: 15, height: 15)
                                    .padding(2).overlay(Circle().stroke(.white, lineWidth: tools.style.color == color ? 1.5 : 0))
                            }.help(name + "色").accessibilityLabel(name + "色")
                        }
                    }
                }.padding(.horizontal, 10).frame(height: 33).background(panel)
            }
        }.frame(width: width, alignment: .trailing).buttonStyle(.plain).environment(\.colorScheme, .dark)
    }

    private var panel: some View {
        RoundedRectangle(cornerRadius: 9).fill(Color(white: 0.13).opacity(0.97))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.22)))
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
    }
    private var separator: some View { Rectangle().fill(.white.opacity(0.23)).frame(width: 1, height: 18).padding(.horizontal, 4) }
    private var drawing: some View {
        HStack(spacing: 2) {
            ForEach(orderedTools, id: \.self) { tool in
                icon(tool.title + " " + (keys[tool] ?? tool.defaultKey).uppercased(), tool.captureSymbol, active: tools.tool == tool) { tools.select(tools.tool == tool ? .select : tool) }
            }
        }
    }
    private var actions: some View {
        HStack(spacing: 2) {
            icon("撤销 ⌘Z", "arrow.uturn.backward", enabled: tools.canUndo) { tools.step(false) }
            icon("重做 ⇧⌘Z", "arrow.uturn.forward", enabled: tools.canRedo) { tools.step(true) }
            separator
            Button { tools.finish(.scrolling) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.and.down.square")
                    Text("长截图").font(.system(size: 12, weight: .medium))
                    Text("S").font(.caption).foregroundStyle(.secondary)
                }.frame(width: 73, height: 28).contentShape(Rectangle())
            }.disabled(!tools.canScroll || tools.hasEdits)
                .help(!tools.canScroll ? "示例图不支持滚动" : tools.hasEdits ? "撤销标注后可长截图" : "长截图 S · 框选后直接向下滚动")
            icon("文字识别 O", "text.viewfinder") { tools.finish(.ocr) }
            if #available(macOS 14.4, *) {
                icon("截图翻译 L", "character.bubble") { tools.finish(.translate) }
            }
            icon("贴图 P", "pin") { tools.finish(.pin) }
            icon("打开编辑器 E", "square.and.pencil") { tools.finish(.editor) }
            icon("保存 ⌘S", "square.and.arrow.down") { tools.finish(.save) }
            separator
            icon("取消 Esc", "xmark") { tools.finish(nil) }
            icon("复制到剪贴板 ↩", "checkmark", active: true) { tools.finish(.copy) }
        }
    }
    private func icon(_ label: String, _ symbol: String, active: Bool = false, enabled: Bool = true,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium)).foregroundStyle(.white)
                .frame(width: 29, height: 28).contentShape(Rectangle())
                .background(active ? Color.blue : .white.opacity(hovering == label ? 0.16 : 0), in: RoundedRectangle(cornerRadius: 5))
        }.onHover { hovering = $0 ? label : nil }.disabled(!enabled).opacity(enabled ? 1 : 0.32)
            .accessibilityLabel(label).help(label)
    }
    private var weight: Int {
        switch tools.tool {
        case .mosaic: return [6, 12, 24].firstIndex(of: tools.style.mosaicBlockSize) ?? 1
        case .number, .text: return [16, 24, 36].firstIndex(of: tools.style.fontSize) ?? 1
        default: return [1.5, 3, 6].firstIndex(of: tools.style.lineWidth) ?? 1
        }
    }
    private func setWeight(_ index: Int) {
        var style = tools.style
        switch tools.tool {
        case .mosaic: style.mosaicBlockSize = [6, 12, 24][index]
        case .text, .number: style.fontSize = [16, 24, 36][index]
        default: style.lineWidth = [1.5, 3, 6][index]
        }
        tools.changeStyle(style)
    }
}
