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
