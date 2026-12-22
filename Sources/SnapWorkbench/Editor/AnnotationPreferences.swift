import SwiftUI

extension AnnotationTool {
    static let reservedKeys = Set("ceglops")
    var defaultKey: String {
        switch self {
        case .select: return "v"
        case .rectangle: return "r"
        case .ellipse: return "u"
        case .line: return "i"
        case .arrow: return "a"
        case .pen: return "b"
        case .text: return "t"
        case .number: return "n"
        case .mosaic: return "m"
        case .redact: return "d"
        case .highlight: return "h"
        case .spotlight: return "f"
        case .magnifier: return "z"
        }
    }
    static func ordered(_ saved: String) -> [Self] {
        var result: [Self] = []
        for tool in saved.split(separator: ",").compactMap({ Self(rawValue: String($0)) }) + allCases where !result.contains(tool) {
            result.append(tool)
        }
        return result
    }
    static func bindings(_ saved: String) -> [Self: String] {
        let keys = saved.split(separator: ",").map(String.init)
        let valid = keys.count == allCases.count && Set(keys).count == keys.count && keys.allSatisfy {
            $0.count == 1 && "abcdefghijklmnopqrstuvwxyz".contains($0) && !reservedKeys.contains(Character($0))
        }
        return Dictionary(uniqueKeysWithValues: zip(allCases, valid ? keys : allCases.map(\.defaultKey)))
    }
    static func forKey(_ key: String) -> Self? {
        bindings(UserDefaults.standard.string(forKey: "annotationKeys") ?? "").first { $0.value == key }?.key
    }
}

struct AnnotationPreferences: View {
    @AppStorage("annotationKeys") private var keys = ""
    @AppStorage("annotationOrder") private var order = ""
    private var tools: [AnnotationTool] { AnnotationTool.ordered(order) }
    private var bindings: [AnnotationTool: String] { AnnotationTool.bindings(keys) }
    var body: some View {
        GroupBox("选区工具栏与单键快捷键") {
            Text("用上下箭头排列工具。选择已占用的字母会交换两个工具的按键。")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(tools, id: \.self) { tool in
                HStack {
                    Image(systemName: tool.captureSymbol).frame(width: 22).foregroundStyle(.blue)
                    Text(tool.title); Spacer()
                    Picker(tool.title, selection: Binding(get: { bindings[tool] ?? tool.defaultKey }, set: { assign($0, to: tool) })) {
                        ForEach(Array("abcdefghijklmnopqrstuvwxyz").filter { !AnnotationTool.reservedKeys.contains($0) }, id: \.self) {
                            Text(String($0).uppercased()).tag(String($0))
                        }
                    }.labelsHidden().frame(width: 70)
                    Button { move(tool, -1) } label: { Image(systemName: "chevron.up") }.disabled(tool == tools.first).help("向前移动")
                    Button { move(tool, 1) } label: { Image(systemName: "chevron.down") }.disabled(tool == tools.last).help("向后移动")
                }.controlSize(.small)
            }
            Button("恢复工具默认设置") { keys = ""; order = "" }
        }
    }
    private func assign(_ value: String, to tool: AnnotationTool) {
        var updated = bindings
        if let previous = updated.first(where: { $0.value == value })?.key { updated[previous] = updated[tool] }
        updated[tool] = value
        keys = AnnotationTool.allCases.compactMap { updated[$0] }.joined(separator: ",")
    }
    private func move(_ tool: AnnotationTool, _ offset: Int) {
        var items = tools
        guard let i = items.firstIndex(of: tool), items.indices.contains(i + offset) else { return }
        items.swapAt(i, i + offset)
        order = items.map(\.rawValue).joined(separator: ",")
    }
}
