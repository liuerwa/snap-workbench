import AppKit
import SwiftUI

private final class ScrollBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// The border never receives mouse events. Only the small action bar is interactive.
@MainActor
final class LiveScrollController: NSWindowController, NSWindowDelegate {
    typealias Capture = @MainActor (CGRect) async throws -> NSImage
    private let region: CGRect
    private let capture: Capture
    private let deliver: (NSImage, CaptureOutput) -> Void
    private let buffer = LiveScrollBuffer()
    private let state = ScrollBarState()
    private let border: NSPanel
    private var loop: Task<Void, Never>?
    private var keys: Any?
    private var requested: CaptureOutput?
    private var closed = false
    private var misses = 0
    private var stationary = 0
    private var autoTarget: Int?
    private var first: NSImage?

    init(region: CGRect, first: NSImage, capture: @escaping Capture = {
        try await ScreenCaptureService.capture(region: $0, includeCursor: false)
    }, deliver: @escaping (NSImage, CaptureOutput) -> Void) {
        self.region = region
        self.first = first
        self.capture = capture
        self.deliver = deliver
        let screen = NSScreen.screens.first { $0.frame.contains(region) } ?? NSScreen.underMouse
        let bar = ScrollBarPanel(contentRect: Self.barFrame(region: region, visible: screen.visibleFrame),
                                 styleMask: .borderless, backing: .buffered, defer: false)
        border = NSPanel(contentRect: region.insetBy(dx: -2, dy: -2), styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        super.init(window: bar)
        for panel in [bar, border] {
            panel.isReleasedWhenClosed = false
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.level = .floating
            panel.collectionBehavior = [.fullScreenAuxiliary]
            panel.isOpaque = false
            panel.backgroundColor = .clear
        }
        border.ignoresMouseEvents = true
        border.hasShadow = false
        border.contentView?.wantsLayer = true
        border.contentView?.layer?.borderWidth = 2
        border.contentView?.layer?.borderColor = NSColor.systemBlue.cgColor
        bar.delegate = self
        bar.isMovableByWindowBackground = true
        bar.contentView = NSHostingView(rootView: ScrollBar(state: state, toggle: { [weak self] in self?.toggleAuto() },
            finish: { [weak self] in self?.finish($0) }, cancel: { [weak self] in self?.close() }))
    }
    required init?(coder: NSCoder) { nil }

    static func barFrame(region: CGRect, visible: CGRect) -> CGRect {
        let size = CGSize(width: 408, height: 80)
        let below = region.minY - 10 - size.height
        let above = region.maxY + 10
        let x = min(visible.maxX - size.width, max(visible.minX, region.midX - size.width / 2))
        let y = min(visible.maxY - size.height, max(visible.minY, region.maxY - size.height))
        let origins = [CGPoint(x: x, y: below), CGPoint(x: x, y: above),
                       CGPoint(x: region.maxX + 10, y: y), CGPoint(x: region.minX - size.width - 10, y: y)]
        return origins.map { CGRect(origin: $0, size: size) }.first(where: visible.contains)
            ?? CGRect(x: x, y: visible.minY + 8, width: size.width, height: size.height)
    }

    override func showWindow(_ sender: Any?) {
        guard loop == nil, !closed else { return }
        border.orderFrontRegardless()
        window?.makeKeyAndOrderFront(nil)
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, !event.isARepeat else { return event }
            switch event.keyCode {
            case 53: self.close()
            case 36, 76: self.finish(.copy)
            default:
                let key = event.charactersIgnoringModifiers?.lowercased()
                if event.modifierFlags.contains(.command), key == "s" { self.finish(.save) }
                else if event.modifierFlags.intersection([.command, .control, .option]).isEmpty, key == "a" { self.toggleAuto() }
                else { return event }
            }
            return nil
        }
        startSampling()
    }

    func startSampling() {
        guard loop == nil, !closed else { return }
        loop = Task { [weak self] in await self?.run() }
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        loop?.cancel(); loop = nil
        if let keys { NSEvent.removeMonitor(keys); self.keys = nil }
        border.orderOut(nil)
    }

    private func run() async {
        while !closed {
            // On Return sample the final viewport even if a previous grab was in flight.
            let finishing = requested != nil
            do {
                let image: NSImage
                if let first { image = first; self.first = nil }
                else { image = try await capture(region) }
                try Task.checkCancellation()
                guard let cg = image.bitmapCGImage else { throw ScrollingStitchError.invalidImage }
                let update = try await buffer.append(cg)
                try Task.checkCancellation()
                state.height = update.height
                if let preview = update.preview { state.preview = try ScrollingImageCodec.image(from: preview) }
                switch update.result {
                case .needsManual:
                    misses += 1
                    if misses >= 2 || finishing {
                        stopAuto()
                        state.warning = "没接上，请往回滚一点，或复制已有部分"
                    }
                case .added, .duplicate:
                    if update.result == .added { state.notice = nil }
                    misses = 0
                    state.warning = nil
                    if state.automatic && requested == nil { scrollIfSafe(duplicate: update.result == .duplicate) }
                }
                if finishing, let requested {
                    if misses > 0 { self.requested = nil; state.busy = false }
                    else { await export(requested); return }
                }
                if requested == nil { try await Task.sleep(for: .milliseconds(state.automatic ? 650 : 240)) }
            } catch is CancellationError { return }
            catch {
                guard !closed else { return }
                stopAuto(); state.busy = false; requested = nil
                state.warning = error.localizedDescription
                state.stopped = true
                return
            }
        }
    }

    func finish(_ output: CaptureOutput) {
        guard !closed, !state.busy, state.height > 0 else { return }
        stopAuto(); state.busy = true
        if state.stopped || state.warning != nil {
            loop?.cancel()
            loop = Task { [weak self] in await self?.export(output) }
        } else { requested = output }
    }

    private func export(_ output: CaptureOutput) async {
        do {
            let cg = try await buffer.render()
            guard !closed, !Task.isCancelled else { return }
            let size = CGSize(width: region.width, height: region.width * CGFloat(cg.height) / CGFloat(cg.width))
            let image = NSImage(cgImage: cg, size: size)
            close()
            deliver(image, output)
        } catch {
            state.stopped = true; state.busy = false; state.warning = error.localizedDescription
        }
    }

    private func stopAuto() {
        state.automatic = false; autoTarget = nil; stationary = 0
    }
    private func toggleAuto() {
        guard !state.busy, !state.stopped else { return }
        if state.automatic { stopAuto(); return }
        guard CGPreflightPostEventAccess() else {
            _ = CGRequestPostEventAccess()
            state.notice = "自动滚动需辅助功能权限，可直接手动滚动"
            return
        }
        state.notice = nil
        state.automatic = true
    }
    private func scrollIfSafe(duplicate: Bool) {
        let mouse = NSEvent.mouseLocation
        if autoTarget == nil && (!region.contains(mouse) || window?.frame.contains(mouse) == true) { return }
        let top = NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: 0)
        let target = top == border.windowNumber ? NSWindow.windowNumber(at: mouse, belowWindowWithWindowNumber: top) : top
        guard region.contains(mouse), target > 0, target != window?.windowNumber, target != border.windowNumber,
              autoTarget == nil || autoTarget == target, CGPreflightPostEventAccess(),
              let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                  wheel1: -Int32(max(1, min(600, region.height * 0.42))), wheel2: 0, wheel3: 0) else {
            stopAuto(); return
        }
        stationary = autoTarget != nil && duplicate ? stationary + 1 : 0
        if stationary >= 2 { stopAuto(); state.notice = "页面已停止滚动，按回车复制"; return }
        autoTarget = target
        wheel.location = CGPoint(x: mouse.x, y: NSScreen.screens[0].frame.maxY - mouse.y)
        wheel.post(tap: .cghidEventTap)
    }
}

@MainActor
private final class ScrollBarState: ObservableObject {
    @Published var preview: NSImage?
    @Published var height = 0
    @Published var automatic = false
    @Published var warning: String?
    @Published var notice: String?
    @Published var busy = false
    @Published var stopped = false
}

private struct ScrollBar: View {
    @ObservedObject var state: ScrollBarState
    let toggle: () -> Void
    let finish: (CaptureOutput) -> Void
    let cancel: () -> Void
    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(.black.opacity(0.4))
                if let preview = state.preview { Image(nsImage: preview).resizable().scaledToFit().padding(3) }
            }.frame(width: 46, height: 60)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(state.warning ?? state.notice ?? (state.automatic ? "鼠标留在选区内，自动向下滚动" : "在选区内向下滚动页面"))
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(state.warning == nil ? Color.white : .orange)
                        .lineLimit(1).minimumScaleFactor(0.8).help(state.warning ?? "滚动时自动拼接，无需单击页面")
                    Spacer(minLength: 3)
                    Text("\(state.height) px").monospacedDigit().foregroundStyle(.secondary).font(.caption)
                }
                HStack(spacing: 12) {
                    Button(state.automatic ? "停止滚动" : "自动滚动", action: toggle).help("自动滚动 A").disabled(state.stopped || state.busy)
                    Button { finish(.editor) } label: { Image(systemName: "pencil") }.help("编辑长图").disabled(state.height == 0 || state.busy)
                    Button { finish(.save) } label: { Image(systemName: "square.and.arrow.down") }.help("保存长图 ⌘S").disabled(state.height == 0 || state.busy)
                    Spacer(minLength: 0)
                    Button { cancel() } label: { Image(systemName: "xmark") }.help("取消 Esc")
                    Button { finish(.copy) } label: {
                        Text(state.busy ? "生成中…" : state.warning == nil ? "完成并复制 ↩" : "复制已有部分 ↩")
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 10).frame(height: 27)
                            .background(Color.blue, in: RoundedRectangle(cornerRadius: 6))
                    }.disabled(state.height == 0 || state.busy)
                }.buttonStyle(.plain).controlSize(.regular)
            }
        }.padding(.horizontal, 12).frame(width: 408, height: 80)
            .background(Color(white: 0.13).opacity(0.97), in: RoundedRectangle(cornerRadius: 12))
            .environment(\.colorScheme, .dark)
    }
}
