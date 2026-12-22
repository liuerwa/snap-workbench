import AppKit
import Testing
@testable import SnapWorkbench

@Suite("贴图、OCR 与历史", .serialized)
@MainActor
struct ProductivityTests {
    @MainActor
    private final class Fixture {
        let root: URL
        let directory: URL
        let suiteName: String
        let defaults: UserDefaults
        let store: HistoryStore

        init(maximumCount: Int = 100) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("SnapWorkbench-Productivity-\(UUID().uuidString)", isDirectory: true)
            directory = root.appendingPathComponent("History", isDirectory: true)
            suiteName = "SnapWorkbench.ProductivityTests.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suiteName))
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            store = HistoryStore(directoryURL: directory, defaults: defaults, maximumCount: maximumCount)
        }

        deinit {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: root)
        }
    }

    private static func image(text: String? = nil) throws -> NSImage {
        let width = text == nil ? 128 : 1000
        let height = text == nil ? 80 : 240
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let text {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            text.draw(at: NSPoint(x: 50, y: 90), withAttributes: [
                .font: NSFont.systemFont(ofSize: 56), .foregroundColor: NSColor.black
            ])
            NSGraphicsContext.restoreGraphicsState()
        }
        return NSImage(cgImage: try #require(context.makeImage()), size: NSSize(width: width / 2, height: height / 2))
    }

    @Test func historyStartsDisabledWithoutCreatingDirectory() throws {
        let fixture = try Fixture()
        fixture.store.add(image: try Self.image())
        #expect(!fixture.store.isEnabled)
        #expect(fixture.store.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
    }

    @Test func historyReadsTheExactSharedDefaultsKeyForEveryAdd() throws {
        let fixture = try Fixture()
        let image = try Self.image()
        fixture.defaults.set(true, forKey: "historyEnabled")
        fixture.store.add(image: image)
        #expect(fixture.store.entries.count == 1)
        fixture.defaults.set(false, forKey: "historyEnabled")
        fixture.store.add(image: image)
        #expect(fixture.store.entries.count == 1)
        #expect(!fixture.store.isEnabled)
    }

    @Test func historyRoundTripsFullPixelSizeAndSurvivesRestart() throws {
        let fixture = try Fixture()
        fixture.store.isEnabled = true
        fixture.store.add(image: try Self.image())
        #expect(fixture.defaults.bool(forKey: "historyEnabled"))
        let entry = try #require(fixture.store.entries.first)
        #expect(entry.fileURL.deletingLastPathComponent().resolvingSymlinksInPath() == fixture.directory.resolvingSymlinksInPath())
        let pixels = try #require(fixture.store.image(for: entry).bitmapCGImage)
        #expect(pixels.width == 128)
        #expect(pixels.height == 80)
        let reloaded = HistoryStore(directoryURL: fixture.directory, defaults: fixture.defaults)
        #expect(reloaded.entries == fixture.store.entries)
        #expect(reloaded.lastError == nil)
    }

    @Test func historyPrunesOldestFilesAndKeepsNewestFirst() throws {
        let fixture = try Fixture(maximumCount: 2)
        try FileManager.default.createDirectory(at: fixture.directory, withIntermediateDirectories: true)
        let data = try #require(Self.image().pngData)
        var urls: [URL] = []
        for timestamp in [1000, 2000, 3000] {
            let url = fixture.directory.appendingPathComponent("snapshot-\(timestamp)-\(UUID().uuidString).png")
            try data.write(to: url)
            urls.append(url)
        }
        fixture.store.refresh()
        #expect(fixture.store.entries.map(\.createdAt) == [Date(timeIntervalSince1970: 3), Date(timeIntervalSince1970: 2)])
        #expect(!FileManager.default.fileExists(atPath: urls[0].path))
        #expect(FileManager.default.fileExists(atPath: urls[2].path))
        fixture.store.isEnabled = true
        fixture.store.add(image: try Self.image())
        #expect(fixture.store.entries.count == 2)
        #expect(!FileManager.default.fileExists(atPath: urls[1].path))
    }

    @Test func historyCanDeleteOneAndClearWhileDisabled() throws {
        let fixture = try Fixture()
        fixture.store.isEnabled = true
        for _ in 0..<3 { fixture.store.add(image: try Self.image()) }
        let entry = try #require(fixture.store.entries.first)
        fixture.store.isEnabled = false
        try fixture.store.delete(entry)
        #expect(fixture.store.entries.count == 2)
        #expect(!FileManager.default.fileExists(atPath: entry.fileURL.path))
        try fixture.store.clear()
        #expect(fixture.store.entries.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path).isEmpty)
    }

    @Test func clearDoesNotDeleteUnrelatedFilesOrFollowSymbolicLinks() throws {
        let fixture = try Fixture()
        fixture.store.isEnabled = true
        fixture.store.add(image: try Self.image())
        let foreign = fixture.directory.appendingPathComponent("其他文件.png")
        let external = fixture.root.appendingPathComponent("外部图片.png")
        let data = try #require(Self.image().pngData)
        try data.write(to: foreign)
        try data.write(to: external)
        let link = fixture.directory.appendingPathComponent("snapshot-1000-\(UUID().uuidString).png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: external)
        fixture.store.refresh()
        #expect(fixture.store.entries.count == 1)
        try fixture.store.clear()
        #expect(FileManager.default.fileExists(atPath: foreign.path))
        #expect(FileManager.default.fileExists(atPath: external.path))
        #expect(FileManager.default.fileExists(atPath: link.path))
    }

    @Test func corruptHistoryImageCanStillBeDeleted() throws {
        let fixture = try Fixture()
        fixture.store.isEnabled = true
        fixture.store.add(image: try Self.image())
        let entry = try #require(fixture.store.entries.first)
        try Data("损坏的图片".utf8).write(to: entry.fileURL)
        #expect(throws: (any Error).self) { try fixture.store.image(for: entry) }
        try fixture.store.delete(entry)
        #expect(fixture.store.entries.isEmpty)
    }

    @Test func historyReportsWriteFailuresWithoutPretendingToRecord() throws {
        let fixture = try Fixture()
        try Data("此路径是文件".utf8).write(to: fixture.root.appendingPathComponent("History"))
        fixture.store.isEnabled = true
        fixture.store.add(image: try Self.image())
        #expect(fixture.store.entries.isEmpty)
        #expect(fixture.store.lastError?.contains("保存历史失败") == true)
    }

    @Test func historyNotifiesObserversWhenPreferenceAndContentsChange() throws {
        let fixture = try Fixture()
        let notifications = NotificationCounter()
        let token = NotificationCenter.default.addObserver(forName: HistoryStore.didChangeNotification, object: fixture.store, queue: nil) { _ in
            notifications.increment()
        }
        defer { NotificationCenter.default.removeObserver(token) }
        fixture.store.isEnabled = true
        fixture.store.add(image: try Self.image())
        try fixture.store.clear()
        #expect(notifications.count == 3)
    }

    @Test func pinFitPreservesAspectAndNeverUpscales() {
        #expect(PinGeometry.fittedSize(CGSize(width: 2000, height: 1000), in: CGSize(width: 500, height: 400)) == CGSize(width: 500, height: 250))
        #expect(PinGeometry.fittedSize(CGSize(width: 100, height: 50), in: CGSize(width: 500, height: 400)) == CGSize(width: 100, height: 50))
    }

    @Test func pinZoomKeepsCursorAnchorAndClampsUniformly() {
        let frame = CGRect(x: -400, y: 300, width: 400, height: 200)
        let anchor = CGPoint(x: -300, y: 350)
        let enlarged = PinGeometry.scaledFrame(frame, by: 2, anchor: anchor)
        #expect(enlarged == CGRect(x: -500, y: 250, width: 800, height: 400))
        let tiny = PinGeometry.scaledFrame(frame, by: 0.0001, anchor: anchor)
        #expect(tiny.height == 32)
        #expect(tiny.width == 64)
        let huge = PinGeometry.scaledFrame(frame, by: 1e6, anchor: anchor)
        #expect(huge.width == 8192)
        #expect(huge.height == 4096)
        #expect(PinGeometry.scaledFrame(frame, by: .nan, anchor: anchor) == frame)
    }

    @Test func ordinaryWindowControllersUseTheirCallersLifetime() throws {
        _ = NSApplication.shared
        let fixture = try Fixture()
        weak var resultReference: OCRResultWindowController?
        weak var historyReference: HistoryWindowController?
        // AppKit's ObjC getters and window setup may autorelease controllers.
        // Check after draining that pool, with every local strong owner gone.
        try autoreleasepool {
            let result = OCRResultWindowController(text: "可编辑的识别文字")
            let history = HistoryWindowController(store: fixture.store, onOpen: { _ in })
            resultReference = result
            historyReference = history
            #expect(result.text == "可编辑的识别文字")
            let scroll = try #require(result.window?.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
            let editor = try #require(scroll.documentView as? NSTextView)
            #expect(editor.isEditable)
            editor.string = "修改后的文字"
            #expect(result.text == "修改后的文字")
            result.close()
            history.close()
        }
        #expect(resultReference == nil)
        #expect(historyReference == nil)
    }

    @Test func pinsStayAliveUntilCloseAndCanRecoverFromPassthrough() throws {
        _ = NSApplication.shared
        let manager = PinManager.shared
        defer { manager.closeAll() }
        weak var firstController: NSWindowController?
        try autoreleasepool {
            let originalWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
            manager.pin(try Self.image())
            manager.pin(try Self.image())
            let pins = NSApp.windows.filter { !originalWindows.contains(ObjectIdentifier($0)) && $0.title.hasPrefix("贴图 ") }
            #expect(pins.count == 2)
            firstController = pins.first?.windowController
            #expect(firstController != nil)
            for window in pins {
                #expect(window is NSPanel)
                #expect(window.level == .floating)
                window.ignoresMouseEvents = true
                window.alphaValue = 0.2
                window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
            }
            manager.unlockAll()
            for window in pins {
                #expect(!window.ignoresMouseEvents)
                #expect(window.alphaValue == 1)
                #expect(NSScreen.screens.contains { $0.visibleFrame.intersects(window.frame) })
            }
            manager.closeAll()
            #expect(pins.allSatisfy { !$0.isVisible })
        }
        #expect(firstController == nil)
    }

    @Test func ocrRecognizesEnglishFromRetinaImage() async throws {
        let text = try await OCRService.recognize(image: Self.image(text: "Hello SnapWorkbench 12345"))
        #expect(text.contains("Hello"))
        #expect(text.contains("12345"))
    }

    @Test func ocrRecognizesChineseLocally() async throws {
        let text = try await OCRService.recognize(image: Self.image(text: "中文文字识别测试"))
        #expect(text.contains("中文"))
        #expect(text.contains("识别"))
    }

    @Test func ocrReturnsEmptyStringForBlankImage() async throws {
        #expect(try await OCRService.recognize(image: Self.image()).isEmpty)
    }

    @Test func ocrRejectsImageWithoutPixels() async {
        await #expect(throws: (any Error).self) {
            try await OCRService.recognize(image: NSImage(size: .zero))
        }
    }

    @Test func ocrHonorsCancellation() async throws {
        let image = try Self.image()
        let task = Task { try await OCRService.recognize(image: image) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

/// Notifications may be posted synchronously by Foundation on different threads.
private final class NotificationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    func increment() { lock.lock(); defer { lock.unlock() }; value += 1 }
}

import CoreImage

@MainActor
struct AdvancedProductivityTests {
    @Test func qrPayloadIsReturnedVerbatimAndNeverOpened() async throws {
        let payload = "https://example.invalid/?test=SnapWorkbench"
        let qr = try #require(CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(payload.utf8)])?.outputImage)
        let scaled = qr.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let border = scaled.extent.insetBy(dx: -60, dy: -60)
        let padded = scaled.composited(over: CIImage(color: .white).cropped(to: border))
        let pixels = try #require(CIContext(options: [.useSoftwareRenderer: true]).createCGImage(padded, from: border))
        let image = NSImage(cgImage: pixels, size: border.size)
        let text = try await OCRService.recognize(image: image)
        #expect(text == payload)
    }
    @Test func pinHistoryIsIndependentOfScreenshotHistory() throws {
        let name = "test.pins.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        defer { defaults.removePersistentDomain(forName: name); try? FileManager.default.removeItem(at: folder) }
        let pins = HistoryStore(directoryURL: folder, defaults: defaults, enabledPreference: "pinHistoryEnabled")
        defaults.set(true, forKey: HistoryStore.enabledKey)
        #expect(!pins.isEnabled)
        pins.add(image: AppCoordinator.demoImage()); #expect(pins.entries.isEmpty)
        pins.isEnabled = true
        pins.add(image: AppCoordinator.demoImage()); #expect(pins.entries.count == 1)
        pins.isEnabled = false
        #expect(defaults.bool(forKey: HistoryStore.enabledKey))
    }
}
