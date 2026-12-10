import AppKit
import SwiftUI

@MainActor
final class WelcomeWindowController: NSWindowController {
    init(onAction: @escaping (ShortcutAction) -> Void, onOpen: @escaping () -> Void, onSettings: @escaping () -> Void) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 660, height: 560), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "SnapWorkbench"; window.center(); window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: WelcomeView(onAction: onAction, onOpen: onOpen, onSettings: onSettings))
        super.init(window: window)
    }
    required init?(coder: NSCoder) { nil }
}

private struct WelcomeView: View {
    let onAction: (ShortcutAction) -> Void
    let onOpen: () -> Void
    let onSettings: () -> Void
    @State private var shortcutRevision = UUID()
    private let symbols = ["viewfinder", "macwindow", "display", "rectangle.portrait.on.rectangle.portrait", "record.circle", "eyedropper"]
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                Image(systemName: "viewfinder").font(.system(size: 42, weight: .medium)).foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 5) { Text("SnapWorkbench").font(.system(size: 28, weight: .bold)); Text("让截图更顺手").font(.title3).foregroundStyle(.secondary) }
                Spacer()
            }
            Text("截图后标注、复制或贴在屏幕上。所有图片、文字识别和录制都在本机处理。").foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(Array(ShortcutAction.allCases.prefix(6).enumerated()), id: \.element) { index, action in
                    Button { onAction(action) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: symbols[index]).font(.system(size: 23)).foregroundStyle(.cyan).frame(width: 30)
                            VStack(alignment: .leading, spacing: 5) { Text(action.title).font(.headline); Text(ShortcutBinding.load(action).display).font(.caption.monospaced()).foregroundStyle(.secondary) }
                            Spacer(); Image(systemName: "arrow.up.right").foregroundStyle(.tertiary)
                        }.padding(15).frame(maxWidth: .infinity, minHeight: 40)
                    }.buttonStyle(.plain).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            HStack { Button("打开图片标注…", action: onOpen); Button("设置与权限…", action: onSettings); Spacer() }
            Divider()
            Label("应用常驻菜单栏，关闭此窗口后仍可使用快捷键。", systemImage: "menubar.rectangle").font(.caption).foregroundStyle(.secondary)
            Label("首次截图需在系统设置中允许屏幕录制权限。", systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
        }.padding(30).frame(width: 660, height: 560)
        .id(shortcutRevision)
        .onReceive(NotificationCenter.default.publisher(for: .shortcutsChanged)) { _ in shortcutRevision = UUID() }
    }
}
