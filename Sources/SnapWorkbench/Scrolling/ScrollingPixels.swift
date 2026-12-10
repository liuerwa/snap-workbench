import Foundation

/// Top-to-bottom, tightly packed, premultiplied RGBA8 pixels. No AppKit or screen access.
struct ScrollingPixels: Sendable, Equatable {
    let width: Int
    let height: Int
    let rgba: [UInt8]

    init(width: Int, height: Int, rgba: [UInt8]) throws {
        guard width > 0, height > 0,
              width <= Int.max / 4 / height, rgba.count == width * height * 4 else {
            throw ScrollingStitchError.invalidImage
        }
        self.width = width
        self.height = height
        self.rgba = rgba
    }

    var byteCount: Int { rgba.count }
}

struct ScrollingLimits: Sendable {
    var maximumInputPixels = 12_000_000
    var maximumStoredBytes = 96 * 1_024 * 1_024
    var maximumOutputPixels = 24_000_000
    var maximumHeight = 60_000
    var maximumFrames = 200
}

enum ScrollingStitchError: LocalizedError, Equatable {
    case invalidImage, differentWidth, memoryLimit, lengthLimit, frameLimit, invalidOverlap, empty

    var errorDescription: String? {
        switch self {
        case .invalidImage: return "图片无效，或解码后的像素数量超出限制。"
        case .differentWidth: return "图片像素宽度不同，请先裁剪到相同宽度。"
        case .memoryLimit: return "已达到像素内存限制，请完成当前长图后另开一组。"
        case .lengthLimit: return "已达到长图最大高度或总像素限制。"
        case .frameLimit: return "已达到最多 200 帧的限制。"
        case .invalidOverlap: return "重叠、固定头部或固定尾部的像素数无效。"
        case .empty: return "尚未接入图片。"
        }
    }
}

struct ScrollingAlignment: Sendable, Equatable {
    /// Overlap between the scrolling content areas, excluding pinned bands.
    let overlap: Int
    let header: Int
    let footer: Int
    let confidence: Double
}

enum ScrollingMatchFailure: String, Sendable {
    case size = "两帧尺寸不同，自动匹配已暂停。"
    case texture = "可辨认的像素细节不足，请调整重叠后手动接入。"
    case ambiguous = "存在多个相似重叠位置（可能是重复列表），请手动确认。"
    case fixedBands = "固定头尾范围不明确，请手动确认重叠。"
    case noMatch = "没有可靠重叠；可能滚动过快、向上滚动或页面内容发生变化。"
}

enum ScrollingMatch: Sendable, Equatable {
    case duplicate
    case aligned(ScrollingAlignment)
    case unmatched(ScrollingMatchFailure)
}

/// Only accepts downward vertical translations. Ambiguous/low-detail matches fail closed.
struct ScrollingPixelMatcher: Sendable {
    var minimumOverlap = 24
    var maximumMeanError = 0.025
    var ambiguityMargin = 0.012
    var minimumConfidence = 0.65

    func match(_ previous: ScrollingPixels, _ next: ScrollingPixels) -> ScrollingMatch {
        guard previous.width == next.width, previous.height == next.height else {
            return .unmatched(.size)
        }
        let height = previous.height
        if previous == next { return .duplicate }
        guard height >= minimumOverlap + 2, previous.width >= 8 else {
            return previous == next ? .duplicate : .unmatched(.texture)
        }
        let xs = samples(from: previous.width / 16, to: previous.width - previous.width / 16, count: 32)
        // Verify all rows, not just a sparse thumbnail (which can alias a repeating list).
        let stationary = (0..<height).map { rowError(previous, $0, next, $0, xs: xs) }
        if stationary.allSatisfy({ $0 <= 0.006 }) {
            // Full-width validation catches narrow changing content omitted by the matching inset.
            if denseError(previous, next, shift: 0, header: 0, footer: 0) <= 0.004 {
                return .duplicate
            }
        }

        let bandLimit = max(1, height / 3)
        let prefix = stationary.prefix(while: { $0 <= 0.006 }).count
        let suffix = stationary.reversed().prefix(while: { $0 <= 0.006 }).count
        // A long blank region cannot establish a trustworthy fixed boundary.
        guard prefix <= bandLimit, suffix <= bandLimit else { return .unmatched(.fixedBands) }
        let header = prefix >= 6 ? prefix : 0
        let footer = suffix >= 6 ? suffix : 0
        if (header > 0 && texture(previous, start: 0, end: header, xs: xs) < 0.018)
            || (footer > 0 && texture(previous, start: height - footer, end: height, xs: xs) < 0.018) {
            return .unmatched(.fixedBands)
        }
        let contentHeight = height - header - footer
        let required = max(minimumOverlap, contentHeight / 8)
        guard contentHeight > required else { return .unmatched(.texture) }

        var candidates: [(shift: Int, error: Double)] = []
        for shift in 1...(contentHeight - required) {
            if shift.isMultiple(of: 32), Task.isCancelled { return .unmatched(.noMatch) }
            let overlap = contentHeight - shift
            let ys = samples(from: 0, to: overlap, count: 48)
            var error = 0.0
            for y in ys {
                error += rowError(previous, header + shift + y, next, header + y, xs: xs)
            }
            error /= Double(ys.count)
            if error <= maximumMeanError { candidates.append((shift, error)) }
        }
        guard !candidates.isEmpty else { return .unmatched(.noMatch) }
        candidates.sort { $0.error < $1.error }
        let best = candidates[0]
        guard best.error <= maximumMeanError * (1 - minimumConfidence) else { return .unmatched(.noMatch) }
        let overlap = contentHeight - best.shift
        guard texture(next, start: header, end: header + overlap, xs: xs) >= 0.018 else {
            return .unmatched(.texture)
        }
        // Even adjacent equal candidates are ambiguous: flat/smooth content has no exact seam.
        if candidates.dropFirst().contains(where: { $0.error <= best.error + ambiguityMargin }) {
            return .unmatched(.ambiguous)
        }
        let verified = denseError(previous, next, shift: best.shift, header: header, footer: footer)
        guard verified <= maximumMeanError * (1 - minimumConfidence) else { return .unmatched(.noMatch) }
        return .aligned(ScrollingAlignment(overlap: overlap, header: header, footer: footer,
                                          confidence: max(0, 1 - verified / maximumMeanError)))
    }

    private func samples(from start: Int, to end: Int, count: Int) -> [Int] {
        guard end > start else { return [] }
        let n = min(count, end - start)
        return (0..<n).map { start + $0 * (end - start) / n }
    }

    private func rowError(_ a: ScrollingPixels, _ ay: Int, _ b: ScrollingPixels, _ by: Int, xs: [Int]) -> Double {
        var sum = 0
        for x in xs {
            let ai = (ay * a.width + x) * 4
            let bi = (by * b.width + x) * 4
            for c in 0..<4 { sum += abs(Int(a.rgba[ai + c]) - Int(b.rgba[bi + c])) }
        }
        return Double(sum) / Double(max(1, xs.count) * 4 * 255)
    }

    private func denseError(_ a: ScrollingPixels, _ b: ScrollingPixels, shift: Int, header: Int, footer: Int) -> Double {
        let overlap = a.height - header - footer - shift
        // Every row, with a denser grid across the entire width, including edge content.
        let xs = samples(from: 0, to: a.width, count: 128)
        var total = 0.0
        for y in 0..<overlap {
            total += rowError(a, header + shift + y, b, header + y, xs: xs)
        }
        return total / Double(max(1, overlap))
    }

    private func texture(_ image: ScrollingPixels, start: Int, end: Int, xs: [Int]) -> Double {
        let ys = samples(from: start, to: end, count: 64)
        guard !ys.isEmpty, !xs.isEmpty else { return 0 }
        var variation = 0
        var count = 0
        for y in ys {
            for x in xs {
                let i = (y * image.width + x) * 4
                let neighbor = (min(y + 1, end - 1) * image.width + min(x + 1, image.width - 1)) * 4
                for c in 0..<3 {
                    variation += abs(Int(image.rgba[i + c]) - Int(image.rgba[neighbor + c]))
                    count += 1
                }
            }
        }
        return Double(variation) / Double(max(1, count) * 255)
    }
}

struct ScrollingStitcher: Sendable {
    enum AppendResult: Sendable, Equatable {
        case added, duplicate, needsManual(ScrollingMatchFailure)
    }

    let limits: ScrollingLimits
    private(set) var frames: [ScrollingPixels] = []
    private(set) var alignments: [ScrollingAlignment] = []
    private(set) var storedBytes = 0
    private(set) var outputHeight = 0
    var width: Int { frames.first?.width ?? 0 }
    var frameCount: Int { frames.count }
    var lastFrame: ScrollingPixels? { frames.last }

    init(limits: ScrollingLimits = ScrollingLimits()) { self.limits = limits }

    /// Transactional: failures never mutate the accepted frames or undo history.
    mutating func append(_ image: ScrollingPixels, manual: ScrollingAlignment? = nil) throws -> AppendResult {
        guard image.width <= limits.maximumInputPixels / image.height else {
            throw ScrollingStitchError.invalidImage
        }
        var alignment: ScrollingAlignment?
        if let previous = frames.last {
            guard previous.width == image.width else { throw ScrollingStitchError.differentWidth }
            if let manual {
                guard manual.header >= 0, manual.footer >= 0, manual.overlap >= 0,
                      manual.header < min(previous.height, image.height),
                      manual.footer < min(previous.height, image.height) - manual.header,
                      manual.overlap < min(previous.height, image.height) - manual.header - manual.footer else {
                    throw ScrollingStitchError.invalidOverlap
                }
                alignment = manual
            } else {
                switch ScrollingPixelMatcher().match(previous, image) {
                case .duplicate: return .duplicate
                case .unmatched(let reason): return .needsManual(reason)
                case .aligned(let value): alignment = value
                }
            }
        }
        guard frameCount < limits.maximumFrames else { throw ScrollingStitchError.frameLimit }
        guard image.byteCount <= limits.maximumStoredBytes - storedBytes else { throw ScrollingStitchError.memoryLimit }
        let height = outputHeight + image.height - (alignment.map { $0.header + $0.overlap + $0.footer } ?? 0)
        guard height <= limits.maximumHeight, height <= limits.maximumOutputPixels / image.width else {
            throw ScrollingStitchError.lengthLimit
        }
        // Do not allow a new fixed-footer trim to erase a preceding join.
        if let alignment, let last = frames.last {
            let previousStart = alignments.last.map { $0.header + $0.overlap } ?? 0
            guard last.height - alignment.footer > previousStart else { throw ScrollingStitchError.invalidOverlap }
        }
        frames.append(image)
        if let alignment { alignments.append(alignment) }
        storedBytes += image.byteCount
        outputHeight = height
        return .added
    }

    @discardableResult
    mutating func undo() -> Bool {
        guard let last = frames.popLast() else { return false }
        storedBytes -= last.byteCount
        let join = alignments.popLast()
        outputHeight -= last.height - (join.map { $0.header + $0.overlap + $0.footer } ?? 0)
        return true
    }

    func render() throws -> ScrollingPixels {
        guard let first = frames.first else { throw ScrollingStitchError.empty }
        let rowBytes = first.width * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * outputHeight)
        var offset = 0
        for index in frames.indices {
            let start = index == 0 ? 0 : alignments[index - 1].header + alignments[index - 1].overlap
            let end = frames[index].height - (index < alignments.count ? alignments[index].footer : 0)
            let slice = frames[index].rgba[(start * rowBytes)..<(end * rowBytes)]
            pixels.replaceSubrange(offset..<(offset + slice.count), with: slice)
            offset += slice.count
        }
        return try ScrollingPixels(width: first.width, height: outputHeight, rgba: pixels)
    }
}
