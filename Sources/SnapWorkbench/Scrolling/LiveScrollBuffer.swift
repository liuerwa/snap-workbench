import CoreGraphics
import Foundation

/// Live capture only needs the previous viewport for matching. Store new rows, not a
/// full Retina screenshot per wheel tick. The separate file stitcher retains undo history.
actor LiveScrollBuffer {
    struct Update: Sendable {
        let result: ScrollingStitcher.AppendResult
        let height: Int
        let preview: ScrollingPixels?
    }
    private let limits: ScrollingLimits
    private var last: ScrollingPixels?
    private var rows = [UInt8]()
    private var count = 0
    private var height = 0

    init(limits: ScrollingLimits = .init()) { self.limits = limits }

    func append(_ image: CGImage) throws -> Update {
        try Task.checkCancellation()
        let next = try ScrollingImageCodec.pixels(from: image, limits: limits)
        var start = 0, trim = 0
        if let last {
            switch ScrollingPixelMatcher().match(last, next) {
            case .duplicate: return Update(result: .duplicate, height: height, preview: nil)
            case .unmatched(let reason):
                // Large white margins and thin lines of text defeat the fixed-band heuristic.
                // Only accept a unique, pixel-exact translation in that case.
                guard let overlap = exactOverlap(last, next) else {
                    return Update(result: .needsManual(reason), height: height, preview: nil)
                }
                start = overlap
            case .aligned(let alignment):
                start = alignment.header + alignment.overlap
                trim = alignment.footer
            }
        }
        let newHeight = height - trim + next.height - start
        let stride = next.width * 4
        guard count < limits.maximumFrames else { throw ScrollingStitchError.frameLimit }
        guard newHeight <= limits.maximumHeight, newHeight <= limits.maximumOutputPixels / next.width else {
            throw ScrollingStitchError.lengthLimit
        }
        guard newHeight <= limits.maximumStoredBytes / stride else { throw ScrollingStitchError.memoryLimit }
        try Task.checkCancellation()
        rows.removeLast(trim * stride)
        rows.append(contentsOf: next.rgba[(start * stride)...])
        count += 1
        height = newHeight
        last = next
        return Update(result: .added, height: height, preview: ScrollingImageCodec.thumbnail(try pixels()))
    }

    private func exactOverlap(_ previous: ScrollingPixels, _ next: ScrollingPixels) -> Int? {
        guard previous.width == next.width, previous.height == next.height, next.width >= 8 else { return nil }
        let stride = next.width * 4
        let minimum = max(24, next.height / 4)
        guard minimum < next.height else { return nil }
        func row(_ image: ScrollingPixels, _ y: Int) -> ArraySlice<UInt8> {
            image.rgba[(y * stride)..<((y + 1) * stride)]
        }
        // Choose a changing row, rather than a white line that would match many offsets.
        guard let anchor = (1..<minimum).first(where: { !row(next, $0).elementsEqual(row(next, $0 - 1)) }) else { return nil }
        var match: Int?
        for shift in 1...(next.height - minimum) {
            if Task.isCancelled { return nil }
            guard row(previous, anchor + shift).elementsEqual(row(next, anchor)),
                  row(previous, anchor + shift - 1).elementsEqual(row(next, anchor - 1)) else { continue }
            guard match == nil else { return nil }
            match = shift
        }
        guard let shift = match, previous.rgba[(shift * stride)...].elementsEqual(next.rgba.prefix((next.height - shift) * stride)) else { return nil }
        return next.height - shift
    }

    func pixels() throws -> ScrollingPixels {
        guard let last else { throw ScrollingStitchError.empty }
        return try ScrollingPixels(width: last.width, height: height, rgba: rows)
    }

    func render() throws -> CGImage { try ScrollingImageCodec.cgImage(from: pixels()) }
}
