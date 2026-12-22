import AppKit
import SwiftUI

enum SamplingSpace: String, CaseIterable {
    case native = "原生", generic = "通用 RGB", sRGB, adobe = "Adobe RGB", p3 = "Display P3"
    var space: NSColorSpace? {
        switch self {
        case .native: return nil
        case .generic: return .genericRGB
        case .sRGB: return .sRGB
        case .adobe: return .adobeRGB1998
        case .p3: return .displayP3
        }
    }
    static var current: Self { Self(rawValue: UserDefaults.standard.string(forKey: "samplingSpace") ?? "") ?? .sRGB }
}

struct ColorCode {
    let hex: String
    let rgb: String
    let components: [Int]
    let name: String
    init(_ color: NSColor, space: SamplingSpace = .current) {
        let target = space.space.flatMap { color.usingColorSpace($0) } ?? color
        let c = target.colorSpace.colorSpaceModel == .rgb ? target : (target.usingColorSpace(.sRGB) ?? NSColor.black)
        let values = [c.redComponent, c.greenComponent, c.blueComponent].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        components = values
        let hueNames = ["红色", "橙色", "黄色", "黄绿", "绿色", "青绿", "青色", "天蓝", "蓝色", "紫色", "品红", "玫红"]
        if c.brightnessComponent < 0.08 { name = "黑色" }
        else if c.saturationComponent < 0.08 { name = c.brightnessComponent > 0.95 ? "白色" : "灰色" }
        else { name = hueNames[Int((c.hueComponent * 12).rounded()) % 12] }
        hex = String(format: "#%02X%02X%02X", values[0], values[1], values[2])
        rgb = "rgb(\(values[0]), \(values[1]), \(values[2]))"
    }
    func formatted(_ template: String) -> String {
        zip(["{r}", "{g}", "{b}", "{hex}"], components.map(String.init) + [hex]).reduce(template) {
            $0.replacingOccurrences(of: $1.0, with: $1.1)
        }
    }
    var custom: String { formatted(UserDefaults.standard.string(forKey: "colorTemplate") ?? "{hex}") }
}

struct ColorPreferences: View {
    @AppStorage("samplingSpace") private var space = SamplingSpace.sRGB.rawValue
    @AppStorage("colorTemplate") private var template = "{hex}"
    var body: some View {
        GroupBox("取色设置") {
            Picker("色彩空间", selection: $space) {
                ForEach(SamplingSpace.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
            }.frame(width: 250)
            TextField("自定义格式", text: $template)
            Text("框选前按 R 复制 RGB，G 复制 HEX，C 复制自定义格式。可用 {r}、{g}、{b}、{hex}。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor
final class ColorResultWindowController: NSWindowController {
    init(color: NSColor) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 390, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "屏幕取色 · " + SamplingSpace.current.rawValue
        window.isReleasedWhenClosed = false
        super.init(window: window)
        let code = ColorCode(color)
        window.contentView = NSHostingView(rootView: VStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: color)).frame(height: 105)
                .overlay(alignment: .bottomLeading) {
                    Text(code.name).foregroundStyle(.white).padding(6).background(.black.opacity(0.65), in: Capsule()).padding(8)
                }
            ForEach([code.hex, code.rgb, code.custom].indices, id: \.self) { index in
                let text = [code.hex, code.rgb, code.custom][index]
                HStack {
                    Text(text).font(.system(.body, design: .monospaced)).textSelection(.enabled).lineLimit(1)
                    Spacer()
                    Button(["复制 HEX", "复制 RGB", "复制自定义"][index]) { ProductivityWindowSupport.copy(text: text) }
                }
            }
        }.padding(22).frame(width: 390, height: 300))
        window.center()
    }
    required init?(coder: NSCoder) { nil }
}
