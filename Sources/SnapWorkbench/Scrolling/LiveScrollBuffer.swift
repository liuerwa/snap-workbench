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
            if last == next { return Update(result: .duplicate, height: height, preview: nil) }
            let match = ScrollingPixelMatcher().match(last, next)
            switch match {
            case .duplicate, .unmatched:
                // Thin text can fall between the matcher's samples. Also allow a
                // changing scrollbar, but never infer motion from the scrollbar alone.
                if let overlap = exactOverlap(last, next) {
                    if overlap == next.height { return Update(result: .duplicate, height: height, preview: nil) }
                    start = overlap
                } else if let seam = articleSeam(last, next) {
                    if seam.shift == 0 { return Update(result: .duplicate, height: height, preview: nil) }
                    start = next.height - seam.shift - seam.footer
                    trim = seam.footer
                } else if case .unmatched(let reason) = match {
                    return Update(result: .needsManual(reason), height: height, preview: nil)
                } else {
                    return Update(result: .duplicate, height: height, preview: nil)
                }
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
        let inset = min(24, next.width / 16) * 4
        func row(_ image: ScrollingPixels, _ y: Int) -> ArraySlice<UInt8> {
            image.rgba[(y * stride + inset)..<((y + 1) * stride - inset)]
        }
        // A blank margin can be taller than the minimum overlap. Find the first
        // transition anywhere and only consider offsets that include that evidence.
        guard let anchor = (1..<next.height).first(where: { !row(next, $0).elementsEqual(row(next, $0 - 1)) }) else { return nil }
        let maxShift = next.height - max(minimum, anchor + 1)
        guard maxShift > 0 else { return nil }
        var match: Int?
        for shift in 0...maxShift {
            if Task.isCancelled { return nil }
            guard row(previous, anchor + shift).elementsEqual(row(next, anchor)),
                  row(previous, anchor + shift - 1).elementsEqual(row(next, anchor - 1)) else { continue }
            guard match == nil else { return nil }
            match = shift
        }
        guard let shift = match else { return nil }
        for y in 0..<(next.height - shift) {
            guard !Task.isCancelled, row(previous, y + shift).elementsEqual(row(next, y)) else { return nil }
        }
        return next.height - shift
    }

    /// Sticky headers and hover highlights can invalidate both the first anchor and
    /// a full overlap comparison. Vote with unique rows, then verify the overlap.
    private func articleSeam(_ old: ScrollingPixels, _ new: ScrollingPixels) -> (shift: Int, footer: Int)? {
        let height = old.height, stride = old.width * 4, inset = min(24, old.width / 16) * 4
        guard old.width == new.width, height == new.height, old.width >= 8, height >= 48 else { return nil }
        func fingerprints(_ image: ScrollingPixels) -> [Int] {
            image.rgba.withUnsafeBytes { bytes in
                (0..<height).map { y in
                    var hash = Hasher()
                    hash.combine(bytes: UnsafeRawBufferPointer(rebasing: bytes[(y * stride + inset)..<((y + 1) * stride - inset)]))
                    return hash.finalize()
                }
            }
        }
        let a = fingerprints(old), b = fingerprints(new)
        guard let first = a.indices.first(where: { a[$0] != b[$0] }),
              let last = a.indices.last(where: { a[$0] != b[$0] }) else { return (0, 0) }
        // Moving the pointer from the selection to the toolbar can toggle one
        // link's hover state before the first wheel event. Keep the original frame.
        if last - first + 1 <= min(32, height / 10),
           Set(a[..<first]).count >= 6, Set(a[(last + 1)...]).count >= 6 { return (0, 0) }
        // Use the changing interior only; the suffix (including any blank padding)
        // is replaced with the corresponding pixels from the newest viewport.
        let top = first, bottom = last + 1
        guard bottom - top >= 32 else { return nil }
        func uniqueRows(_ keys: [Int]) -> [Int: Int] {
            var positions = [Int: Int]()
            for y in top..<bottom {
                let key = keys[y]
                positions[key] = positions[key] == nil ? y : -1
            }
            return positions
        }
        let previous = uniqueRows(a), current = uniqueRows(b)
        var votes = [Int: Int]()
        for (key, y) in current where y >= 0 {
            guard let oldY = previous[key], oldY >= 0, oldY != y else { continue }
            votes[oldY - y, default: 0] += 1
        }
        guard let (shift, support) = votes.max(by: { $0.value < $1.value }), shift > 0,
              support >= 6, support * 4 >= votes.values.reduce(0, +) * 3 else { return nil }
        let overlap = bottom - top - shift
        guard overlap >= max(24, height / 4) else { return nil }
        var errors = 0, moving = 0, firstMatch = bottom, lastMatch = top
        for y in top..<(bottom - shift) {
            if Task.isCancelled { return nil }
            let lhs = old.rgba[((y + shift) * stride + inset)..<((y + shift + 1) * stride - inset)]
            let rhs = new.rgba[(y * stride + inset)..<((y + 1) * stride - inset)]
            if !lhs.elementsEqual(rhs) {
                errors += 1
            } else if a[y] != b[y], current[b[y]] == y, previous[b[y]] == y + shift {
                firstMatch = min(firstMatch, y); lastMatch = y
                moving += 1
            }
        }
        guard moving >= 6, lastMatch - firstMatch >= overlap / 3,
              errors <= overlap / 10, errors <= moving / 2 else { return nil }
        return (shift, height - bottom)
    }

    func pixels() throws -> ScrollingPixels {
        guard let last else { throw ScrollingStitchError.empty }
        return try ScrollingPixels(width: last.width, height: height, rgba: rows)
    }

    func render() throws -> CGImage { try ScrollingImageCodec.cgImage(from: pixels()) }
}
