import AppKit
import CoreMedia

/// RecordingWindowController is the only integration entry point; these types remain module-local.
enum RecordingFailure: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

enum RecordingSource: String, CaseIterable, Identifiable {
    case display = "屏幕", window = "窗口", region = "区域"
    var id: String { rawValue }
}

enum RecordingQuality: String, CaseIterable, Identifiable {
    case compact = "节省空间", balanced = "均衡", high = "高清"
    var id: String { rawValue }
    var maximumDimension: CGFloat {
        switch self { case .compact: return 1280; case .balanced: return 1920; case .high: return 3840 }
    }
    func bitRate(width: Int, height: Int, fps: Int) -> Int {
        let bitsPerPixel: Double
        switch self { case .compact: bitsPerPixel = 0.07; case .balanced: bitsPerPixel = 0.11; case .high: bitsPerPixel = 0.17 }
        return max(800_000, min(60_000_000, Int(Double(width * height * fps) * bitsPerPixel)))
    }
}

struct RecordingOptions {
    var source: RecordingSource = .display
    var displayID: CGDirectDisplayID = 0
    var windowID: CGWindowID = 0
    /// AppKit global coordinates, origin at bottom left, confined to one display.
    var region: CGRect?
    var fps = 30
    var quality: RecordingQuality = .balanced
    var showsCursor = true
    var showClicks = false
    var systemAudio = false
    var microphone = false
}

enum RecordingGeometry {
    /// SCK sourceRect uses display-local points with its origin at the top left.
    static func sourceRect(globalRegion: CGRect, screenFrame: CGRect) throws -> CGRect {
        guard finite(globalRegion), finite(screenFrame), screenFrame.width > 0, screenFrame.height > 0 else {
            throw RecordingFailure.message("录制区域坐标无效，请重新框选。")
        }
        let clipped = globalRegion.standardized.intersection(screenFrame)
        guard !clipped.isNull, clipped.width >= 4, clipped.height >= 4 else {
            throw RecordingFailure.message("请在所选屏幕内框选至少 4 × 4 点的区域。")
        }
        return CGRect(x: clipped.minX - screenFrame.minX, y: screenFrame.maxY - clipped.maxY,
                      width: clipped.width, height: clipped.height)
    }

    static func outputSize(points: CGSize, scale: CGFloat, maximumDimension: CGFloat) throws -> (width: Int, height: Int) {
        guard points.width.isFinite, points.height.isFinite, scale.isFinite, maximumDimension.isFinite,
              points.width >= 2, points.height >= 2, scale > 0, maximumDimension >= 2 else {
            throw RecordingFailure.message("录制尺寸无效，请刷新屏幕或窗口列表。")
        }
        let width = points.width * scale, height = points.height * scale
        guard width.isFinite, height.isFinite else { throw RecordingFailure.message("录制尺寸过大。") }
        let ratio = min(1, maximumDimension / max(width, height))
        // H.264 requires even dimensions. Downscale without stretching or exceeding the selected cap.
        return (max(2, Int((width * ratio / 2).rounded(.down)) * 2),
                max(2, Int((height * ratio / 2).rounded(.down)) * 2))
    }

    private static func finite(_ rect: CGRect) -> Bool {
        [rect.origin.x, rect.origin.y, rect.width, rect.height].allSatisfy(\.isFinite)
    }
}

struct RecordingTrimRange: Equatable {
    let start: Double
    let end: Double
    var duration: Double { end - start }
    var cmTimeRange: CMTimeRange {
        CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                    end: CMTime(seconds: end, preferredTimescale: 600))
    }

    init(start: Double, end: Double, assetDuration: Double) throws {
        guard start.isFinite, end.isFinite, assetDuration.isFinite, assetDuration > 0,
              start >= 0, end > start, end <= assetDuration else {
            throw RecordingFailure.message("时间范围无效：需满足 0 ≤ 起点 < 终点 ≤ 视频时长。")
        }
        guard end - start >= 1.0 / 600 else {
            throw RecordingFailure.message("裁剪片段太短，请至少保留 1/600 秒。")
        }
        self.start = start
        self.end = end
    }

    /// Accept seconds, mm:ss, or hh:mm:ss, including fractional seconds.
    static func parse(_ text: String) -> Double? {
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":").split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(fields.count) else { return nil }
        var result = 0.0
        for (index, field) in fields.enumerated() {
            guard !field.isEmpty, let value = Double(field), value.isFinite, value >= 0,
                  fields.count == 1 || index == 0 || value < 60,
                  index == fields.count - 1 || value.rounded(.down) == value else { return nil }
            result = result * 60 + value
        }
        return result.isFinite ? result : nil
    }
}

enum RecordingTime {
    static func label(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00:00" }
        let total = Int(min(seconds, Double(Int.max / 2)))
        return String(format: "%02d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }
}

/// Track acceptance is intentionally independent for video and each audio source.
struct RecordingTimeline {
    private(set) var origin: CMTime?
    private var last: [Int: CMTime] = [:]

    mutating func begin(at time: CMTime) -> Bool {
        guard origin == nil, time.isNumeric else { return false }
        origin = time
        return true
    }

    func accepts(_ time: CMTime, track: Int) -> Bool {
        guard let origin, time.isNumeric, CMTimeCompare(time, origin) >= 0 else { return false }
        return last[track].map { CMTimeCompare(time, $0) > 0 } ?? true
    }

    mutating func didAppend(_ time: CMTime, track: Int) { last[track] = time }
}

/// MainActor close fan-out: registration happens before the first shutdown task is launched.
/// Repeated window/app shutdown callers must each resume, including callers arriving after finish.
@MainActor
final class RecordingCloseCompletion {
    private(set) var hasStarted = false
    private var hasFinished = false
    private var completions: [() -> Void] = []

    @discardableResult
    func begin(_ completion: @escaping () -> Void) -> Bool {
        if hasFinished { completion(); return false }
        completions.append(completion)
        guard !hasStarted else { return false }
        hasStarted = true
        return true
    }

    func finish() {
        guard hasStarted, !hasFinished else { return }
        hasFinished = true
        let callbacks = completions
        completions.removeAll()
        callbacks.forEach { $0() }
    }
}
