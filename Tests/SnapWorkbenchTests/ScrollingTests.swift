import Testing
import AppKit
@testable import SnapWorkbench

@Suite("Scrolling pixel matching and stitching")
struct ScrollingTests {
    private func pixel(x: Int, y: Int, seed: UInt64 = 1) -> [UInt8] {
        var n = UInt64(y + 1) &* 0x9e3779b97f4a7c15 ^ UInt64(x + 1) &* 0xbf58476d1ce4e5b9 ^ seed
        n = (n ^ (n >> 30)) &* 0xbf58476d1ce4e5b9
        n = (n ^ (n >> 27)) &* 0x94d049bb133111eb
        n ^= n >> 31
        return [UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n >> 16), 255]
    }

    private func frame(start: Int = 0, width: Int = 64, height: Int = 120,
                       header: Int = 0, footer: Int = 0, seed: UInt64 = 1, period: Int? = nil) throws -> ScrollingPixels {
        var bytes: [UInt8] = []
        for y in 0..<height {
            let row: Int
            if y < header { row = 100_000 + y }
            else if y >= height - footer { row = 200_000 + y - (height - footer) }
            else { row = period.map { (start + y - header) % $0 } ?? (start + y - header) }
            for x in 0..<width { bytes += pixel(x: x, y: row, seed: seed) }
        }
        return try ScrollingPixels(width: width, height: height, rgba: bytes)
    }

    @Test func findsOverlapAndRendersExactPixels() throws {
        let first = try frame(), second = try frame(start: 35)
        let match = ScrollingPixelMatcher().match(first, second)
        guard case .aligned(let alignment) = match else {
            Issue.record("Expected a unique overlap, got \(match)"); return
        }
        #expect(alignment.overlap == 85)
        #expect(alignment.header == 0 && alignment.footer == 0)
        #expect(alignment.confidence == 1)
        var stitcher = ScrollingStitcher()
        #expect(try stitcher.append(first) == .added)
        #expect(try stitcher.append(second) == .added)
        #expect(try stitcher.render() == frame(height: 155))
    }

    @Test func duplicateDoesNotIncreaseHeightOrUndoHistory() throws {
        let first = try frame()
        var stitcher = ScrollingStitcher()
        _ = try stitcher.append(first)
        #expect(try stitcher.append(first) == .duplicate)
        #expect(stitcher.frameCount == 1)
        #expect(stitcher.outputHeight == 120)
        #expect(stitcher.storedBytes == first.byteCount)
        #expect(stitcher.undo() == true)
        #expect(stitcher.outputHeight == 0)
        #expect(stitcher.undo() == false)
    }

    @Test func unrelatedFramesNeverMutateAcceptedResult() throws {
        let first = try frame(), unrelated = try frame(seed: 999)
        #expect(ScrollingPixelMatcher().match(first, unrelated) == .unmatched(.noMatch))
        var stitcher = ScrollingStitcher()
        _ = try stitcher.append(first)
        #expect(try stitcher.append(unrelated) == .needsManual(.noMatch))
        #expect(try stitcher.render() == first)
        #expect(stitcher.frameCount == 1)
    }

    @Test func lowConfidenceMatchIsRejectedEvenWithUniqueOffset() throws {
        let first = try frame()
        var changed = try frame(start: 35).rgba
        for index in changed.indices where index % 4 != 3 {
            changed[index] = UInt8(min(255, Int(changed[index]) + 7))
        }
        let second = try ScrollingPixels(width: 64, height: 120, rgba: changed)
        #expect(ScrollingPixelMatcher().match(first, second) == .unmatched(.noMatch))
    }

    @Test func repeatedListsAreAmbiguous() throws {
        let first = try frame(period: 12), next = try frame(start: 5, period: 12)
        #expect(ScrollingPixelMatcher().match(first, next) == .unmatched(.ambiguous))
    }

    @Test func fixedHeaderAndFooterAreKeptExactlyOnceAcrossThreeFrames() throws {
        var stitcher = ScrollingStitcher()
        _ = try stitcher.append(frame(header: 12, footer: 10))
        #expect(try stitcher.append(frame(start: 25, header: 12, footer: 10)) == .added)
        #expect(try stitcher.append(frame(start: 50, header: 12, footer: 10)) == .added)
        #expect(stitcher.alignments.last?.header == 12)
        #expect(stitcher.alignments.last?.footer == 10)
        #expect(stitcher.outputHeight == 170)
        #expect(try stitcher.render() == frame(height: 170, header: 12, footer: 10))
        #expect(stitcher.undo() == true)
        #expect(try stitcher.render() == frame(height: 145, header: 12, footer: 10))
    }

    @Test func blankPinnedBandRequiresManualConfirmation() throws {
        var a = try frame().rgba, b = try frame(start: 25).rgba
        for index in 0..<(64 * 20 * 4) { a[index] = 255; b[index] = 255 }
        let first = try ScrollingPixels(width: 64, height: 120, rgba: a)
        let second = try ScrollingPixels(width: 64, height: 120, rgba: b)
        #expect(ScrollingPixelMatcher().match(first, second) == .unmatched(.fixedBands))
    }

    @Test func upwardMotionAndVerySmallOverlapAreRejected() throws {
        let first = try frame(start: 40)
        if case .aligned = ScrollingPixelMatcher().match(first, try frame(start: 10)) {
            Issue.record("Upward motion must not append pixels")
        }
        if case .aligned = ScrollingPixelMatcher().match(try frame(), try frame(start: 110)) {
            Issue.record("Ten pixels is not enough evidence")
        }
    }

    @Test func manualJoinSupportsZeroOverlapAndDifferentHeights() throws {
        let first = try frame(), second = try frame(start: 120, height: 80)
        var stitcher = ScrollingStitcher()
        _ = try stitcher.append(first)
        #expect(try stitcher.append(second) == .needsManual(.size))
        #expect(try stitcher.append(second, manual: ScrollingAlignment(overlap: 0, header: 0, footer: 0, confidence: 0)) == .added)
        #expect(try stitcher.render() == frame(height: 200))
        #expect(stitcher.undo() == true)
        #expect(try stitcher.render() == first)
    }

    @Test func invalidManualOverlapIsTransactional() throws {
        let first = try frame()
        var stitcher = ScrollingStitcher()
        _ = try stitcher.append(first)
        #expect(throws: ScrollingStitchError.invalidOverlap) {
            try stitcher.append(first, manual: ScrollingAlignment(overlap: 120, header: 0, footer: 0, confidence: 0))
        }
        #expect(stitcher.frameCount == 1)
        #expect(try stitcher.render() == first)
    }

    @Test func dimensionsAndResourceLimitsAreEnforced() throws {
        #expect(throws: ScrollingStitchError.invalidImage) { try ScrollingPixels(width: 0, height: 1, rgba: []) }
        #expect(throws: ScrollingStitchError.invalidImage) { try ScrollingPixels(width: Int.max, height: 2, rgba: []) }
        let first = try frame(), second = try frame(start: 35)
        let manual = ScrollingAlignment(overlap: 85, header: 0, footer: 0, confidence: 0)
        var limits = ScrollingLimits()
        limits.maximumStoredBytes = first.byteCount * 2 - 1
        var memory = ScrollingStitcher(limits: limits)
        _ = try memory.append(first)
        #expect(throws: ScrollingStitchError.memoryLimit) { try memory.append(second, manual: manual) }
        #expect(memory.frameCount == 1)
        limits = ScrollingLimits()
        limits.maximumHeight = 140
        var length = ScrollingStitcher(limits: limits)
        _ = try length.append(first)
        #expect(throws: ScrollingStitchError.lengthLimit) { try length.append(second, manual: manual) }
        #expect(length.outputHeight == 120)
        limits = ScrollingLimits()
        limits.maximumOutputPixels = 64 * 140
        var area = ScrollingStitcher(limits: limits)
        _ = try area.append(first)
        #expect(throws: ScrollingStitchError.lengthLimit) { try area.append(second, manual: manual) }
        limits = ScrollingLimits()
        limits.maximumFrames = 1
        var count = ScrollingStitcher(limits: limits)
        _ = try count.append(first)
        #expect(throws: ScrollingStitchError.frameLimit) { try count.append(second, manual: manual) }
        var width = ScrollingStitcher()
        _ = try width.append(first)
        #expect(throws: ScrollingStitchError.differentWidth) { try width.append(frame(width: 32)) }
    }

    @Test func cgImageConversionPreservesRowOrderAndRGBA() throws {
        let pixels = try frame(width: 16, height: 30)
        let cgImage = try ScrollingImageCodec.cgImage(from: pixels)
        #expect(try ScrollingImageCodec.pixels(from: cgImage) == pixels)
        let preview = ScrollingImageCodec.thumbnail(pixels)
        #expect(preview == pixels)
    }

    @Test func cancelledEngineOperationDoesNotCommit() async throws {
        let engine = ScrollingCaptureEngine()
        let image = try ScrollingImageCodec.cgImage(from: frame())
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await engine.append(cgImage: image)
        }
        do { _ = try await task.value; Issue.record("Expected cancellation") }
        catch is CancellationError { }
        let snapshot = await engine.snapshot()
        #expect(snapshot.count == 0)
    }

    @Test func engineRetainsFailedFrameUntilManualDecision() async throws {
        let engine = ScrollingCaptureEngine()
        let first = try frame(), unrelated = try frame(seed: 900)
        _ = try await engine.append(cgImage: ScrollingImageCodec.cgImage(from: first))
        #expect(try await engine.append(cgImage: ScrollingImageCodec.cgImage(from: unrelated)) == .needsManual(.noMatch))
        let pending = await engine.snapshot()
        #expect(pending.count == 1 && pending.pendingHeight == 120)
        try await engine.applyManual(overlap: 0, header: 0, footer: 0)
        let joined = await engine.snapshot()
        #expect(joined.count == 2 && joined.height == 240 && joined.pendingHeight == 0)
        await engine.undo()
        #expect(try await engine.render() == first)
    }
}

extension ScrollingTests {
    @Test func liveScrollSkipsDuplicatesAndRecoversAfterOverscroll() async throws {
        let buffer = LiveScrollBuffer()
        func image(_ offset: Int) throws -> CGImage { try ScrollingImageCodec.cgImage(from: frame(start: offset)) }
        let first = try await buffer.append(image(0))
        #expect(first.height == 120 && first.preview != nil)
        let duplicate = try await buffer.append(image(0))
        #expect(duplicate.result == .duplicate && duplicate.preview == nil)
        let missed = try await buffer.append(image(145))
        #expect(missed.result == .needsManual(.noMatch) && missed.height == 120)
        let recovered = try await buffer.append(image(42))
        #expect(recovered.height == 162)
        #expect(try await buffer.pixels() == frame(height: 162))
    }

    @Test func liveScrollStoresOnlyNewRowsAndPreservesPinnedBands() async throws {
        var limits = ScrollingLimits()
        limits.maximumStoredBytes = 64 * 4 * 180
        let buffer = LiveScrollBuffer(limits: limits)
        for offset in stride(from: 0, through: 60, by: 10) {
            let cg = try ScrollingImageCodec.cgImage(from: frame(start: offset, header: 12, footer: 10))
            let update = try await buffer.append(cg)
            #expect(update.height == offset + 120)
        }
        let extra = try ScrollingImageCodec.cgImage(from: frame(start: 70, header: 12, footer: 10))
        await #expect(throws: ScrollingStitchError.memoryLimit) { try await buffer.append(extra) }
        #expect(try await buffer.pixels() == frame(height: 180, header: 12, footer: 10))
    }

    @MainActor @Test func liveBarAvoidsSelectionAndStaysOnSecondaryScreen() {
        let visible = CGRect(x: -1200, y: -120, width: 1200, height: 820)
        for rect in [CGRect(x: -1090, y: 110, width: 960, height: 555),
                     CGRect(x: -1110, y: -80, width: 990, height: 537),
                     CGRect(x: -1160, y: -95, width: 610, height: 780)] {
            let bar = LiveScrollController.barFrame(region: rect, visible: visible)
            #expect(!bar.intersects(rect))
            #expect(visible.contains(bar))
        }
        #expect(visible.contains(LiveScrollController.barFrame(region: visible, visible: visible)))
    }

    // AppKit shares the main actor with unrelated test suites. Give each phase
    // its own watchdog and never call finish before the expected capture arrived.
    @MainActor private func waitForScrollPhase(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while !ready() && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(ready())
    }

    @MainActor @Test func liveControllerStartsWithFrozenPixelsAndCopiesFinalViewportOnce() async throws {
        _ = NSApplication.shared
        let first = try ScrollingImageCodec.image(from: frame())
        let second = try ScrollingImageCodec.image(from: frame(start: 30))
        let final = try ScrollingImageCodec.image(from: frame(start: 60))
        var samples = 0
        var results: [NSImage] = []
        let controller = LiveScrollController(region: CGRect(x: 100, y: 100, width: 32, height: 60), first: first, capture: { _ in
            samples += 1
            return samples == 1 ? second : final
        }, deliver: { image, output in
            #expect(output == .copy)
            results.append(image)
        })
        defer { controller.close() }
        controller.startSampling()
        try await waitForScrollPhase { samples > 0 }
        controller.finish(.copy)
        controller.finish(.editor)
        try await waitForScrollPhase { !results.isEmpty }
        #expect(results.count == 1)
        let output = try #require(results.first)
        #expect(output.size == CGSize(width: 32, height: 90))
        #expect(try ScrollingImageCodec.pixels(from: #require(output.bitmapCGImage)) == frame(height: 180))
    }

    @Test func liveScrollAcceptsSparsePageOnlyWithExactOverlap() async throws {
        let buffer = LiveScrollBuffer()
        var bytes = [UInt8](repeating: 255, count: 64 * 150 * 4)
        for y in [18, 42, 94, 133] {
            for x in 8..<(y / 4 + 16) { bytes[(y * 64 + x) * 4] = 0 }
        }
        func crop(_ y: Int) throws -> CGImage {
            try ScrollingImageCodec.cgImage(from: ScrollingPixels(width: 64, height: 120,
                rgba: Array(bytes[(y * 256)..<((y + 120) * 256)])))
        }
        _ = try await buffer.append(crop(0))
        let update = try await buffer.append(crop(30))
        #expect(update.height == 150)
        #expect(try await buffer.pixels().rgba == bytes)
    }
}

extension ScrollingTests {
    @Test func toolbarClickScrollsInsideSelectionAndLocksTheWindow() throws {
        let region = CGRect(x: -900, y: 200, width: 600, height: 500)
        let bar = CGRect(x: -804, y: 110, width: 408, height: 80)
        let button = CGPoint(x: -720, y: 140)
        let center = CGPoint(x: -600, y: 450)
        func windowAt(_ point: CGPoint) -> Int? { point == center ? 42 : nil }
        var target = try #require(LiveScrollTarget(mouse: button, region: region, bar: bar, windowAt: windowAt))
        #expect(target.step(mouse: button, region: region, bar: bar, duplicate: true, windowAt: windowAt) == .scroll(center))
        #expect(target.step(mouse: button, region: region, bar: bar, duplicate: false, windowAt: { _ in 99 }) == .changedWindow)
        #expect(target.step(mouse: .zero, region: region, bar: bar, duplicate: false, windowAt: windowAt) == .leftRegion)
        #expect(LiveScrollTarget(mouse: .zero, region: region, bar: bar, windowAt: windowAt) == nil)
        #expect(LiveScrollTarget(mouse: button, region: region, bar: bar, windowAt: { _ in nil }) == nil)
    }

    @Test func autoScrollAvoidsOverlappingToolbarAndDistinguishesNoMovementFromEnd() throws {
        let region = CGRect(x: 20, y: 10, width: 500, height: 180)
        let bar = CGRect(x: 50, y: 50, width: 408, height: 80)
        let mouse = CGPoint(x: 130, y: 100)
        func windowAt(_ p: CGPoint) -> Int? { region.contains(p) && !bar.contains(p) ? 20 : nil }
        var target = try #require(LiveScrollTarget(mouse: mouse, region: region, bar: bar, windowAt: windowAt))
        func step(_ duplicate: Bool) -> LiveScrollTarget.Step {
            target.step(mouse: mouse, region: region, bar: bar, duplicate: duplicate, windowAt: windowAt)
        }
        let inside = CGPoint(x: 270, y: 145)
        #expect(step(true) == .scroll(inside))
        #expect(step(true) == .scroll(inside))
        #expect(step(true) == .noMovement)
        target = try #require(LiveScrollTarget(mouse: inside, region: region, bar: bar, windowAt: windowAt))
        for duplicate in [true, false, true] {
            #expect(target.step(mouse: inside, region: region, bar: bar, duplicate: duplicate, windowAt: windowAt) == .scroll(inside))
        }
        #expect(target.step(mouse: inside, region: region, bar: bar, duplicate: true, windowAt: windowAt) == .reachedEnd)
    }

    @MainActor @Test func transientCaptureFailureRetriesWithoutDroppingAcceptedPixels() async throws {
        _ = NSApplication.shared
        let first = try ScrollingImageCodec.image(from: frame())
        let second = try ScrollingImageCodec.image(from: frame(start: 30))
        var attempts = 0
        var output: NSImage?
        let controller = LiveScrollController(region: CGRect(x: 100, y: 100, width: 64, height: 120), first: first, capture: { _ in
            attempts += 1
            if attempts == 1 { throw NSError(domain: "temporary", code: -1) }
            if attempts == 2 { throw CancellationError() }
            return second
        }, deliver: { image, _ in output = image })
        defer { controller.close() }
        controller.startSampling()
        try await waitForScrollPhase { attempts >= 3 }
        controller.finish(.copy)
        try await waitForScrollPhase { output != nil }
        #expect(attempts >= 3)
        #expect(try ScrollingImageCodec.pixels(from: #require(output?.bitmapCGImage)) == frame(height: 150))
    }

    @Test func sparsePageWithMovingScrollbarAndTallWhitespace() async throws {
        let buffer = LiveScrollBuffer()
        func viewport(offset: Int, thumb: Int) throws -> CGImage {
            var bytes = [UInt8](repeating: 255, count: 128 * 160 * 4)
            for y in [15, 96, 125, 177] where (offset..<(offset + 160)).contains(y) {
                for x in 20..<(y / 4 + 24) { bytes[((y - offset) * 128 + x) * 4] = 0 }
            }
            for y in thumb..<(thumb + 42) {
                for x in 122..<128 { bytes[(y * 128 + x) * 4] = 0 }
            }
            return try ScrollingImageCodec.cgImage(from: ScrollingPixels(width: 128, height: 160, rgba: bytes))
        }
        _ = try await buffer.append(viewport(offset: 0, thumb: 0))
        let stationary = try await buffer.append(viewport(offset: 0, thumb: 8))
        #expect(stationary.result == .duplicate)
        let moved = try await buffer.append(viewport(offset: 30, thumb: 16))
        #expect(moved.result == .added && moved.height == 190)
        let backward = try await buffer.append(viewport(offset: 0, thumb: 0))
        #expect(backward.height == 190)
    }

    @Test func liveScrollDoesNotGuessRepeatedRows() async throws {
        let buffer = LiveScrollBuffer()
        _ = try await buffer.append(ScrollingImageCodec.cgImage(from: frame(period: 12)))
        let result = try await buffer.append(ScrollingImageCodec.cgImage(from: frame(start: 5, period: 12)))
        #expect(result.result == .needsManual(.ambiguous))
        #expect(result.height == 120)
    }
}

extension ScrollingTests {
    // A sparse article with a sticky navigation bar, bottom controls and a
    // changing hover highlight. The edges and the first visible row are not anchors.
    private func article(offset: Int, height: Int = 280, hover: Int? = nil,
                         seed: Int = 0) throws -> ScrollingPixels {
        let width = 224
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            let line = y + offset
            let pinned = y < 28 || y >= height - 20
            for x in 0..<width {
                let value: UInt8
                if pinned {
                    value = x < 110 ? 221 : 235
                } else if let hover, (hover..<(hover + 6)).contains(y), (52..<130).contains(x) {
                    value = 177
                } else if line % 20 < 8, x >= 44, x < 155,
                          (x * 13 + line * 7 + seed) % 19 < 3 + (line / 20 + seed) % 7 {
                    value = 22
                } else { continue }
                let i = (y * width + x) * 4
                bytes[i] = value; bytes[i + 1] = value; bytes[i + 2] = value
            }
        }
        return try ScrollingPixels(width: width, height: height, rgba: bytes)
    }

    @Test func scrollingArticleRefreshesPreviewAndHeightWithStickyBars() async throws {
        let buffer = LiveScrollBuffer()
        for offset in [0, 37, 115, 158] {
            let update = try await buffer.append(ScrollingImageCodec.cgImage(from: article(offset: offset)))
            try #require(update.result == .added)
            #expect(update.height == 280 + offset)
            #expect(update.preview != nil)
        }
        #expect(try await buffer.pixels() == article(offset: 0, height: 438))
    }

    @Test func hoverAloneDoesNotBlockTheFirstScroll() async throws {
        let buffer = LiveScrollBuffer()
        _ = try await buffer.append(ScrollingImageCodec.cgImage(from: article(offset: 0)))
        let hover = try await buffer.append(ScrollingImageCodec.cgImage(from: article(offset: 0, hover: 110)))
        #expect(hover.result == .duplicate && hover.height == 280)
        let moved = try await buffer.append(ScrollingImageCodec.cgImage(from: article(offset: 51, hover: 110)))
        #expect(moved.result == .added && moved.height == 331 && moved.preview != nil)
    }

    @Test func liveArticleAllowsSmallHoverChangesButNotDifferentOrReversedContent() async throws {
        let buffer = LiveScrollBuffer()
        for offset in [0, 51, 103] {
            let update = try await buffer.append(ScrollingImageCodec.cgImage(from: article(offset: offset, hover: 110)))
            try #require(update.result == .added)
            #expect(update.height == 280 + offset && update.preview != nil)
        }
        let accepted = try await buffer.pixels()
        for invalid in [try article(offset: 51), try article(offset: 140, seed: 4)] {
            let update = try await buffer.append(ScrollingImageCodec.cgImage(from: invalid))
            #expect(update.result != .added)
            #expect(try await buffer.pixels() == accepted)
        }
    }
}

extension ScrollingTests {
    // A side panel starts animating after the first scroll. It changes pixels on
    // every row, although the overlapping article in the center is still readable.
    private func dynamicPage(_ offset: Int, tick: Int, tint: Int = 0) throws -> CGImage {
        let source = try article(offset: offset)
        var bytes = source.rgba
        for y in 0..<source.height {
            for x in 0..<source.width {
                let i = (y * source.width + x) * 4
                if x >= 172 {
                    let value = UInt8((tick * 57 + y * 17 + x * 5) % 235)
                    for c in 0..<3 { bytes[i + c] = value }
                } else if tint > 0 {
                    for c in 0..<3 { bytes[i + c] -= UInt8((y + x + c) % (tint + 1)) }
                }
            }
        }
        return try ScrollingImageCodec.cgImage(from: ScrollingPixels(width: source.width, height: source.height, rgba: bytes))
    }

    @Test func animationStartingMidCaptureDoesNotBreakTheArticleSeam() async throws {
        let buffer = LiveScrollBuffer()
        for (index, offset) in [0, 37, 88, 159, 172, 269, 337].enumerated() {
            let cg = index < 2 ? try ScrollingImageCodec.cgImage(from: article(offset: offset)) : try dynamicPage(offset, tick: index)
            let update = try await buffer.append(cg)
            try #require(update.result == .added)
            #expect(update.height == 280 + offset)
        }
        let output = try await buffer.pixels()
        let expected = try article(offset: 0, height: 617)
        let matches = (0..<617).allSatisfy { y in
            let start = y * 224 * 4
            let row = start..<(start + 172 * 4)
            return output.rgba[row].elementsEqual(expected.rgba[row])
        }
        #expect(matches)
    }

    @Test func noisyPageCanRecoverFromGapWithoutAppendingMissingContent() async throws {
        let buffer = LiveScrollBuffer()
        _ = try await buffer.append(dynamicPage(0, tick: 0))
        let moved = try await buffer.append(dynamicPage(81, tick: 1, tint: 4))
        try #require(moved.height == 361)
        let accepted = try await buffer.pixels()
        for offset in [480, 515, 0] {
            let rejected = try await buffer.append(dynamicPage(offset, tick: 2))
            #expect(rejected.result != .added && rejected.height == 361)
            #expect(try await buffer.pixels() == accepted)
        }
        let recovered = try await buffer.append(dynamicPage(155, tick: 3))
        #expect(recovered.height == 435 && recovered.preview != nil)
    }
}

extension ScrollingTests {
    @Test func sidebarMotionAloneDoesNotAdvanceTheCapture() async throws {
        let buffer = LiveScrollBuffer()
        _ = try await buffer.append(dynamicPage(0, tick: 0))
        let idle = try await buffer.append(dynamicPage(0, tick: 1))
        #expect(idle.result == .duplicate && idle.height == 280)
        #expect(try await buffer.append(dynamicPage(73, tick: 2)).height == 353)
    }

    @Test func twoIndependentlyMovingPanesHaveNoSafeSeam() throws {
        let original = try frame(start: 60, width: 192)
        let left = try frame(start: 113, width: 192)
        for offset in [93, 28] {
            let right = try frame(start: offset, width: 192)
            var bytes = left.rgba
            for y in 0..<120 {
                let range = ((y * 192 + 96) * 4)..<((y + 1) * 192 * 4)
                bytes[range] = right.rgba[range]
            }
            let split = try ScrollingPixels(width: 192, height: 120, rgba: bytes)
            #expect(LiveScrollMotion.match(original, split) == nil)
        }
    }

    @MainActor @Test func finishWaitsForTransientFrameToSettle() async throws {
        _ = NSApplication.shared
        let first = try ScrollingImageCodec.image(from: frame())
        let second = try ScrollingImageCodec.image(from: frame(start: 35))
        let transition = try ScrollingImageCodec.image(from: frame(seed: 600))
        let last = try ScrollingImageCodec.image(from: frame(start: 72))
        var controller: LiveScrollController?
        var samples = 0
        var output: NSImage?
        controller = LiveScrollController(region: CGRect(x: 100, y: 100, width: 64, height: 120), first: first, capture: { _ in
            samples += 1
            if samples == 1 { controller?.finish(.copy); return second }
            return samples == 2 ? transition : last
        }, deliver: { image, _ in output = image })
        defer { controller?.close(); controller = nil }
        controller?.startSampling()
        try await waitForScrollPhase { output != nil || samples > 6 }
        let result = try #require(output?.bitmapCGImage)
        #expect(try ScrollingImageCodec.pixels(from: result) == frame(height: 192))
    }
}

extension ScrollingTests {
    @Test func stationaryNavigationDoesNotVetoScrollingBodyOrDriveItAlone() async throws {
        let fixed = try frame(width: 192)
        func viewport(_ offset: Int, movingSidebar: Bool) throws -> CGImage {
            var bytes = try frame(start: offset, width: 192).rgba
            for y in 0..<120 {
                let range = movingSidebar ? (64..<192) : (0..<64)
                let row = ((y * 192 + range.lowerBound) * 4)..<((y * 192 + range.upperBound) * 4)
                bytes[row] = fixed.rgba[row]
            }
            return try ScrollingImageCodec.cgImage(from: ScrollingPixels(width: 192, height: 120, rgba: bytes))
        }
        let buffer = LiveScrollBuffer()
        _ = try await buffer.append(viewport(0, movingSidebar: false))
        let sidebar = try await buffer.append(viewport(25, movingSidebar: true))
        #expect(sidebar.height == 120 && sidebar.result != .added)
        for offset in [12, 35, 82, 145] {
            let update = try await buffer.append(viewport(offset, movingSidebar: false))
            #expect(update.height == 120 + offset && update.result == .added)
        }
    }
}

extension ScrollingTests {
    @Test func wheelPaceAdaptsToAccelerationAndTransientFailures() {
        var pace = LiveScrollPace()
        #expect(pace.nextStep(points: 500, viewportPixels: 1000, advanced: 0) == 80)
        #expect(pace.nextStep(points: 500, viewportPixels: 1000, advanced: 320) == 40)
        pace.pauseForRetry()
        pace.pauseForRetry()
        #expect(pace.nextStep(points: 500, viewportPixels: 1000, advanced: 24) == 20)
        #expect(pace.nextStep(points: 500, viewportPixels: 1000, advanced: 90) == 25)
        for _ in 0..<30 { _ = pace.nextStep(points: 500, viewportPixels: 1000, advanced: 50) }
        #expect(pace.nextStep(points: 500, viewportPixels: 1000, advanced: 0) == 100)
        #expect(pace.nextStep(points: 2000, viewportPixels: 2000, advanced: 0) == 300)
    }
}
