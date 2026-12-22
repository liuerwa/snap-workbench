import Foundation
import CoreMedia
import Testing
@testable import SnapWorkbench

struct RecordingGeometryTests {
    @Test func convertsAppKitRegionOnOffsetDisplay() throws {
        let screen = CGRect(x: -1920, y: 200, width: 1920, height: 1080)
        let rect = try RecordingGeometry.sourceRect(globalRegion: CGRect(x: -1820, y: 980, width: 400, height: 200), screenFrame: screen)
        #expect(rect == CGRect(x: 100, y: 100, width: 400, height: 200))
    }

    @Test func clipsToSingleDisplay() throws {
        let rect = try RecordingGeometry.sourceRect(globalRegion: CGRect(x: -20, y: -10, width: 120, height: 100),
                                                     screenFrame: CGRect(x: 0, y: 0, width: 200, height: 200))
        #expect(rect == CGRect(x: 0, y: 110, width: 100, height: 90))
        #expect(throws: (any Error).self) {
            try RecordingGeometry.sourceRect(globalRegion: CGRect(x: 300, y: 300, width: 10, height: 10),
                                               screenFrame: CGRect(x: 0, y: 0, width: 200, height: 200))
        }
    }

    @Test func rejectsNonFiniteAndTinyRegions() {
        for rect in [CGRect(x: CGFloat.nan, y: 0, width: 20, height: 20), CGRect(x: 0, y: 0, width: 3, height: 10)] {
            #expect(throws: (any Error).self) {
                try RecordingGeometry.sourceRect(globalRegion: rect, screenFrame: CGRect(x: 0, y: 0, width: 200, height: 200))
            }
        }
    }

    @Test func h264DimensionsAreEvenAndCapped() throws {
        let large = try RecordingGeometry.outputSize(points: CGSize(width: 3024, height: 1964), scale: 2, maximumDimension: 1920)
        #expect(large.width == 1920)
        #expect(large.height % 2 == 0)
        #expect(abs(Double(large.width) / Double(large.height) - 3024.0 / 1964.0) < 0.005)
        let small = try RecordingGeometry.outputSize(points: CGSize(width: 101, height: 81), scale: 1, maximumDimension: 1280)
        #expect(small.width == 100 && small.height == 80)
        #expect(throws: (any Error).self) {
            try RecordingGeometry.outputSize(points: .zero, scale: 2, maximumDimension: 1920)
        }
    }
}

struct RecordingTrimTests {
    @Test func parsesSecondsAndClockTimes() {
        #expect(RecordingTrimRange.parse(" 12.5 ") == 12.5)
        #expect(RecordingTrimRange.parse("01:20.25") == 80.25)
        #expect(RecordingTrimRange.parse("1：02：03.5") == 3723.5)
        for text in ["", "NaN", "inf", "-1", "1:60", "1::2", "1:2:3:4", "1.5:20", "00:-2"] {
            #expect(RecordingTrimRange.parse(text) == nil, "Must reject \(text)")
        }
    }

    @Test func validatesRangeAndProducesExactCMTime() throws {
        let range = try RecordingTrimRange(start: 1.5, end: 4.25, assetDuration: 10)
        #expect(range.duration == 2.75)
        #expect(range.cmTimeRange.start.seconds == 1.5)
        #expect(range.cmTimeRange.duration.seconds == 2.75)
        for pair in [(-1.0, 1.0), (1, 1), (2, 1), (0, 11), (Double.nan, 2), (0, Double.infinity), (0, 0.0001)] {
            #expect(throws: (any Error).self) {
                try RecordingTrimRange(start: pair.0, end: pair.1, assetDuration: 10)
            }
        }
    }

    @Test func audioIsOptInAndTimeFormattingIsStable() {
        let options = RecordingOptions()
        #expect(!options.systemAudio && !options.microphone)
        #expect(options.showsCursor)
        #expect(RecordingTime.label(3661) == "01:01:01")
        #expect(RecordingTime.label(.infinity) == "00:00:00")
    }
}

struct RecordingTimelineTests {
    @Test func dropsPreVideoAudioAndNonMonotonicSamplesPerTrack() {
        var timeline = RecordingTimeline()
        let time: (Double) -> CMTime = { CMTime(seconds: $0, preferredTimescale: 48_000) }
        #expect(!timeline.accepts(time(10), track: 1))
        let invalidStart = timeline.begin(at: .invalid)
        let initialStart = timeline.begin(at: time(10))
        let duplicateStart = timeline.begin(at: time(11))
        #expect(!invalidStart)
        #expect(initialStart)
        #expect(!duplicateStart)
        #expect(!timeline.accepts(time(9), track: 1))
        #expect(timeline.accepts(time(10), track: 0))
        timeline.didAppend(time(11), track: 0)
        #expect(!timeline.accepts(time(11), track: 0))
        #expect(!timeline.accepts(time(10.5), track: 0))
        #expect(timeline.accepts(time(10.5), track: 1))
        timeline.didAppend(time(10.5), track: 1)
        #expect(timeline.accepts(time(10.25), track: 2))
        #expect(!timeline.accepts(.indefinite, track: 2))
    }
}

struct RecordingFileTests {
    @Test func lateWriterCannotRecreateCancelledOutput() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let destination = folder.appendingPathComponent("original.mp4")
        try Data("original".utf8).write(to: destination)
        let transaction = try RecordingFileTransaction(destination: destination)
        transaction.discard()
        #expect(throws: (any Error).self) { try Data("late".utf8).write(to: transaction.staging) }
        let empty = try RecordingFileTransaction(destination: destination)
        try Data().write(to: empty.staging)
        #expect(throws: (any Error).self) { try empty.commit() }
        #expect(try Data(contentsOf: destination) == Data("original".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["original.mp4"])
    }

    @Test func stagesReplacesAndDiscardsWithoutTouchingOriginal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let destination = directory.appendingPathComponent("existing.mov")
        try Data("original".utf8).write(to: destination)
        let discarded = try RecordingFileTransaction(destination: destination)
        try Data("partial".utf8).write(to: discarded.staging)
        discarded.discard()
        #expect(try Data(contentsOf: destination) == Data("original".utf8))
        let transaction = try RecordingFileTransaction(destination: destination)
        try Data("complete".utf8).write(to: transaction.staging)
        try transaction.commit()
        #expect(try Data(contentsOf: destination) == Data("complete".utf8))
        #expect(!FileManager.default.fileExists(atPath: transaction.staging.path))
        let hardLink = directory.appendingPathComponent("linked.mov")
        try FileManager.default.linkItem(at: destination, to: hardLink)
        #expect(RecordingFileTransaction.sameFile(destination, hardLink))
        #expect(RecordingFileTransaction.sameFile(destination, destination))
        #expect(!RecordingFileTransaction.sameFile(destination, directory.appendingPathComponent("other.mov")))
    }
}

struct RecordingShutdownTests {
    @Test @MainActor func concurrentCloseAndLateCloseEachCompleteExactlyOnce() {
        let gate = RecordingCloseCompletion()
        var counts = [0, 0, 0, 0]
        let first = gate.begin { counts[0] += 1 }
        let second = gate.begin { counts[1] += 1 }
        let third = gate.begin { counts[2] += 1 }
        #expect(first)
        #expect(!second && !third)
        #expect(counts == [0, 0, 0, 0])
        gate.finish()
        gate.finish()
        #expect(counts == [1, 1, 1, 0])
        let late = gate.begin { counts[3] += 1 }
        #expect(!late)
        #expect(counts == [1, 1, 1, 1])
    }

    @Test @MainActor func reentrantCloseCallbackCannotLoseAContinuation() {
        let gate = RecordingCloseCompletion()
        var completed = 0
        gate.begin {
            completed += 1
            gate.begin { completed += 1 }
            gate.finish()
        }
        gate.finish()
        #expect(completed == 2)
    }
}
