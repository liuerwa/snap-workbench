import AppKit
import SwiftUI

private final class ScrollBarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class ScrollBarHost: NSHostingView<ScrollBar> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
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
    private var missedSince: ContinuousClock.Instant?
    private var nextWheel: ContinuousClock.Instant?
    private var wheelHeight = 0
    private var viewportPixels = 0
    private var pace = LiveScrollPace()
    private var autoTarget: LiveScrollTarget?
    private var first: NSImage?

    init(region: CGRect, first: NSImage, capture: Capture? = nil,
         deliver: @escaping (NSImage, CaptureOutput) -> Void) {
        self.region = region
        self.first = first
        self.capture = capture ?? ScreenCaptureService.liveCapture()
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
        bar.contentView = ScrollBarHost(rootView: ScrollBar(state: state, toggle: { [weak self] in self?.toggleAuto() },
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
        var failures = 0
        while !closed && !Task.isCancelled {
            // On Return sample the final viewport even if a previous grab was in flight.
            let started = ContinuousClock.now
            let finishing = requested != nil
            let frozen = first != nil
            do {
                let image: NSImage
                if let first { image = first; self.first = nil }
                else {
                    do {
                        image = try await capture(region)
                        if failures > 0 { state.notice = nil; failures = 0 }
                    } catch {
                        // A single failed screenshot must not end a healthy session. Don't
                        // send another wheel event until we have seen the last movement.
                        try Task.checkCancellation()
                        failures += 1
                        guard failures <= 2, !(error is AppError) else { throw error }
                        state.notice = "采集暂时中断，正在重试…"
                        try await Task.sleep(for: .milliseconds(180))
                        continue
                    }
                }
                try Task.checkCancellation()
                guard let cg = image.bitmapCGImage else { throw ScrollingStitchError.invalidImage }
                let update = try await buffer.append(cg)
                try Task.checkCancellation()
                state.height = update.height
                let mouse = NSEvent.mouseLocation
                state.mouseInside = region.contains(mouse) && window?.frame.contains(mouse) != true
                if let preview = update.preview { state.preview = try ScrollingImageCodec.image(from: preview) }
                // Sample the real viewport immediately after dismissing the frozen overlay.
                if frozen { viewportPixels = cg.height; continue }
                switch update.result {
                case .needsManual(let reason):
                    // No more synthetic wheel events while a seam is uncertain.
                    // Give transient layout/animation frames time to settle.
                    let since = missedSince ?? .now
                    missedSince = since
                    if state.automatic { pace.pauseForRetry() }
                    if reason == .size || since.duration(to: .now) >= .milliseconds(450) {
                        stopAuto()
                        switch reason {
                        case .size: state.warning = "画面尺寸变化，请重新框选"
                        case .ambiguous: state.warning = "内容重复，请回滚到有明显区别的位置"
                        case .texture: state.warning = "细节不足，请回滚到有文字或图片的位置"
                        case .fixedBands, .noMatch: state.warning = "请慢慢回滚，直到预览恢复"
                        }
                    } else if since.duration(to: .now) >= .milliseconds(170) {
                        state.notice = "正在重新匹配，请稍停一下"
                    }
                case .added, .duplicate:
                    if missedSince != nil || update.result == .added { state.notice = nil }
                    missedSince = nil
                    state.warning = nil
                    // Sample during smooth scrolling too. Judge progress over a
                    // complete wheel interval, not from the last pair of frames.
                    if state.automatic && requested == nil {
                        // Give delayed applications the full original 550 ms to respond.
                        let unchanged = wheelHeight == update.height
                        let extra: Duration = unchanged ? .milliseconds(285) : .zero
                        if nextWheel.map({ started >= $0.advanced(by: extra) }) ?? true {
                            scrollIfSafe(duplicate: unchanged)
                        }
                    }
                }
                if finishing, let requested {
                    if missedSince == nil { await export(requested); return }
                    if state.warning != nil { self.requested = nil; state.busy = false }
                }
                if requested == nil || finishing {
                    // Include the screenshot and matching time in the frame budget.
                    let idle = update.result == .duplicate && !state.automatic
                    let deadline = started.advanced(by: .milliseconds(idle ? 135 : 85))
                    try await Task.sleep(until: max(deadline, ContinuousClock.now.advanced(by: .milliseconds(10))), clock: .continuous)
                }
            } catch {
                guard !closed, !Task.isCancelled else { return }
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

    private func stopAuto(_ notice: String? = nil) {
        state.automatic = false
        autoTarget = nil
        nextWheel = nil
        wheelHeight = 0
        pace = LiveScrollPace()
        state.notice = notice
    }

    private func targetWindow(at point: CGPoint) -> Int? {
        let top = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
        let id = top == border.windowNumber ? NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: top) : top
        guard id > 0, NSApp.window(withWindowNumber: id) == nil else { return nil }
        return id
    }

    private func toggleAuto() {
        guard !state.busy, !state.stopped else { return }
        if state.automatic { stopAuto(); return }
        guard state.warning == nil else { return }
        guard CGPreflightPostEventAccess() else {
            _ = CGRequestPostEventAccess()
            state.notice = "自动滚动需辅助功能权限，可直接手动滚动"
            return
        }
        guard let target = LiveScrollTarget(mouse: NSEvent.mouseLocation, region: region,
                                            bar: window?.frame ?? .null, windowAt: targetWindow) else {
            state.notice = "请将鼠标放到蓝框内的正文上，按 A 重试"
            return
        }
        autoTarget = target
        state.notice = nil
        state.automatic = true
    }

    private func scrollIfSafe(duplicate: Bool) {
        guard CGPreflightPostEventAccess() else { stopAuto("请允许辅助功能，或手动滚动"); return }
        guard var target = autoTarget else { stopAuto(); return }
        let step = target.step(mouse: NSEvent.mouseLocation, region: region, bar: window?.frame ?? .null,
                               duplicate: duplicate, windowAt: targetWindow)
        switch step {
        case .leftRegion: stopAuto("鼠标已离开，自动滚动已暂停")
        case .changedWindow: stopAuto("目标窗口变化，自动滚动已暂停")
        case .reachedEnd: stopAuto("页面已停止滚动，按回车复制")
        case .noMovement: stopAuto("页面未移动，请把鼠标放到正文上按 A 重试")
        case .scroll(let point):
            let amount = pace.nextStep(points: region.height, viewportPixels: viewportPixels,
                                       advanced: nextWheel == nil ? 0 : state.height - wheelHeight)
            guard let screen = NSScreen.screens.first,
                  let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: -amount, wheel2: 0, wheel3: 0) else {
                stopAuto("无法发送滚动，请改用手动滚动"); return
            }
            autoTarget = target
            wheel.flags = []
            wheel.location = CGPoint(x: point.x, y: screen.frame.maxY - point.y)
            wheelHeight = state.height
            nextWheel = ContinuousClock.now.advanced(by: .milliseconds(265))
            wheel.post(tap: .cghidEventTap)
        }
    }
}

@MainActor
private final class ScrollBarState: ObservableObject {
    @Published var preview: NSImage?
    @Published var height = 0
    @Published var mouseInside = false
    @Published var automatic = false
    @Published var warning: String?
    @Published var notice: String?
    @Published var busy = false
    @Published var stopped = false

    var guidance: String {
        if let warning { return warning }
        if let notice { return notice }
        if automatic { return "正在自动向下滚动" }
        return mouseInside ? "向下滚动页面，回车复制" : "请把鼠标移到蓝框内再向下滚动"
    }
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
                    Text(state.guidance)
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(state.warning == nil ? Color.white : .orange)
                        .lineLimit(1).minimumScaleFactor(0.8).help(state.guidance)
                    Spacer(minLength: 3)
                    Text("\(state.height) px").monospacedDigit().foregroundStyle(.secondary).font(.caption)
                }
                HStack(spacing: 12) {
                    Button(state.automatic ? "停止滚动" : "自动滚动", action: toggle).help("自动滚动 A").disabled(state.stopped || state.busy || state.warning != nil)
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
