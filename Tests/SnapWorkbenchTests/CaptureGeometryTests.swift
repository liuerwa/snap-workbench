import Testing
import AppKit
@testable import SnapWorkbench

struct CaptureGeometryTests {
    @Test func testRetinaCropFlipsYAxis() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let crop = CaptureGeometry.pixelRect(region: CGRect(x: 100, y: 200, width: 300, height: 150), screen: screen, pixelSize: CGSize(width: 2880, height: 1800))
        #expect(crop == CGRect(x: 200, y: 1100, width: 600, height: 300))
    }
    @Test func testNegativeOriginDisplay() {
        let screen = CGRect(x: -1920, y: 300, width: 1920, height: 1080)
        #expect(CaptureGeometry.sourceRect(region: CGRect(x: -1800, y: 400, width: 200, height: 150), screen: screen) == CGRect(x: 120, y: 830, width: 200, height: 150))
    }
    @Test func testOutOfBoundsClipsAndNonIntersectionIsEmpty() {
        let screen = CGRect(x: 0, y: 0, width: 100, height: 100)
        #expect(CaptureGeometry.sourceRect(region: CGRect(x: -10, y: 90, width: 30, height: 30), screen: screen) == CGRect(x: 0, y: 0, width: 20, height: 10))
        #expect(CaptureGeometry.sourceRect(region: CGRect(x: 200, y: 200, width: 10, height: 10), screen: screen) == .zero)
    }
    @Test func testShortcutDefaultsHaveNoDuplicateBindings() {
        let values = ShortcutAction.allCases.map { ShortcutBinding.defaults(for: $0) }
        #expect(Set(values.map { "\($0.modifiers):\($0.keyCode)" }).count == values.count)
    }
}

@Suite("截图选区与工具栏")
struct SelectionGeometryTests {
    let screen = CGRect(x: 0, y: 0, width: 900, height: 600)
    let region = CGRect(x: 40, y: 50, width: 300, height: 180)

    @Test func oppositeEdgeRemainsFixed() {
        let handles = SelectionHandle.allCases.filter { $0 != .move }
        #expect(handles.count == 8)
        for (index, handle) in handles.enumerated() {
            let opposite = handles[(index + 4) % 8]
            for delta: CGFloat in [-2000, -5, 0, 5, 2000] {
                let result = handle.adjust(region, dx: delta, dy: delta, in: screen)
                #expect(screen.contains(result))
                #expect(result.width >= 2 && result.height >= 2)
                #expect(opposite.center(in: result) == opposite.center(in: region))
            }
        }
    }
    @Test func movingDoesNotChangeDimensions() {
        let result = SelectionHandle.move.adjust(region, dx: -200, dy: 600, in: screen)
        #expect(result == CGRect(x: 0, y: 420, width: 300, height: 180))
    }
    @Test func toolbarAvoidsEdgesAndSelectionWheneverPossible() {
        let safe = screen.insetBy(dx: 8, dy: 8)
        for y in [0, 10, 100, 390] {
            let rect = CGRect(x: 0, y: y, width: 80, height: 180)
            let frame = CaptureGeometry.toolbarFrame(selection: rect, size: CGSize(width: 636, height: 76), bounds: safe)
            #expect(safe.contains(frame))
            #expect(!rect.intersects(frame))
        }
        #expect(safe.contains(CaptureGeometry.toolbarFrame(selection: screen, size: CGSize(width: 636, height: 76), bounds: safe)))
    }
    @Test func windowsRespectFrontToBackOrderAndNegativeOrigins() {
        let display = CGRect(x: -800, y: 200, width: 800, height: 600)
        let frames = [CGRect(x: -200, y: -100, width: 300, height: 200),
                      CGRect(x: 60, y: 80, width: 140, height: 200),
                      CGRect(x: -700, y: 0, width: 650, height: 380)]
        let windows = CaptureGeometry.localWindows(frames, screen: display, primaryTop: 800)
        #expect(windows == [CGRect(x: 600, y: 500, width: 200, height: 100), CGRect(x: 100, y: 220, width: 650, height: 380)])
    }
    @Test func establishedShortcutsRemainStable() {
        let original: [ShortcutAction] = [.region, .window, .screen, .scrolling, .recording, .color, .lastRegion]
        for (index, action) in original.enumerated() {
            #expect(ShortcutBinding.defaults(for: action).display == "⌃⇧\(index + 1)")
        }
    }
}
