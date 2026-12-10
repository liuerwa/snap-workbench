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
