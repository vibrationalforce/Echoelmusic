import Foundation
import XCTest
@testable import EchoelCore

final class BeatMontageTests: XCTestCase {
    private let bar: Tick = 3_840
    private let rate = MediaFile.videoTimeBase

    @discardableResult
    private func camera(_ seconds: Int, at start: Tick = 0, skip: Int = 0,
                        in song: inout Project) throws -> MediaID {
        let track = TrackID(), region = RegionID()
        let name = "Camera \(song.tracks.count)"
        let file = MediaFile(name: name, path: "Media/\(name).mov",
                             frameCount: (seconds + skip) * 48_000, sampleRate: rate, kind: .video)
        try Command.addTrack(id: track, name: name, kind: .video, index: nil).apply(to: &song)
        try Command.addMedia(file).apply(to: &song)
        try Command.placeVideo(track: track, id: region, media: file.id, start: start).apply(to: &song)
        if skip > 0 {
            try Command.trimRegion(track: track, region, offset: skip * 48_000,
                                   length: seconds * 48_000).apply(to: &song)
        }
        return file.id
    }

    private func assertCoverage(_ cuts: [VideoPlan.Segment], seconds: Double,
                                file: StaticString = #filePath, line: UInt = #line) {
        var next = 0
        for cut in cuts {
            XCTAssertEqual(Int((cut.songSeconds * rate).rounded()), next, file: file, line: line)
            XCTAssertGreaterThanOrEqual(cut.duration, 1 / 3.0, file: file, line: line)
            next += Int((cut.duration * rate).rounded())
        }
        XCTAssertEqual(next, Int((seconds * rate).rounded()), file: file, line: line)
    }

    func testOneLongTakeAt150BPMUsesNewWindowsAndAllFourGrids() throws {
        var song = Project(tempo: 150)
        try camera(48, skip: 3, in: &song)
        let before = try ProjectCodec.encode(song)
        for (pace, count) in zip(BeatMontage.Pace.allCases, [32, 16, 8, 4]) {
            let cuts = try BeatMontage.program(in: song, range: 0...8 * bar, pace: pace, rotation: 0)
            XCTAssertEqual(cuts.count, count)
            assertCoverage(cuts, seconds: 12.8)
            XCTAssertEqual(Set(cuts.map(\.fileSeconds)).count, count)
            for (i, cut) in cuts.enumerated() {
                XCTAssertEqual(cut.songSeconds, Double(i) * 12.8 / Double(count), accuracy: 1e-10)
                XCTAssertGreaterThanOrEqual(cut.fileSeconds, 3)
                XCTAssertLessThanOrEqual(cut.fileSeconds + cut.duration, 51)
            }
            let other = try BeatMontage.program(in: song, range: 0...8 * bar, pace: pace, rotation: 1)
            XCTAssertNotEqual(cuts.first?.fileSeconds, other.first?.fileSeconds)
            XCTAssertEqual(cuts.map(\.songSeconds), other.map(\.songSeconds))
        }
        XCTAssertEqual(try ProjectCodec.encode(song), before)
    }

    func testVisibleFootageAcrossTheSongAlternatesWithoutRevealingCoveredOrMutedShots() throws {
        var song = Project(tempo: 120)
        try camera(40, in: &song)
        let muted = try XCTUnwrap(song.tracks.first)
        try Command.setMute(muted.id, true).apply(to: &song)
        let top = try camera(6, skip: 1, in: &song)
        try camera(4, in: &song) // Completely hidden.
        let lower = try camera(12, skip: 5, in: &song)
        let range = 10 * bar ... 14 * bar // No picture here. Recut only the visible camera spans.
        let cuts = try BeatMontage.program(in: song, range: range, pace: .bar, rotation: 0)
        XCTAssertEqual(cuts.map(\.media), [top, lower, top, lower])
        for cut in cuts {
            let start = cut.media == lower ? 11.0 : 1.0
            XCTAssertGreaterThanOrEqual(cut.fileSeconds, start)
            XCTAssertLessThanOrEqual(cut.fileSeconds + cut.duration, start + 6)
        }
        let other = try BeatMontage.program(in: song, range: range, pace: .bar, rotation: 1)
        XCTAssertEqual(other.map(\.media), [lower, top, lower, top])
        XCTAssertEqual(other, try BeatMontage.program(in: song, range: range, pace: .bar, rotation: 1))
        assertCoverage(other, seconds: 8)
    }

    func testRampedTempoAndOddMeterLandOnTheActualGridAtANonzeroOrigin() throws {
        var song = Project(tempo: 146)
        song.tempoChanges = [.init(tick: 3 * bar, bpm: 73, curve: .linear)]
        song.timeSignatureChanges = [.init(tick: 3 * bar, signature: TimeSignature(5, 8))]
        try camera(40, in: &song)
        let start = bar, stop = 3 * bar + 2 * 2_400
        let map = song.tempoMap
        func at(_ tick: Tick, from: Tick) -> Double {
            ((map.seconds(at: tick) * rate).rounded() - (map.seconds(at: from) * rate).rounded()) / rate
        }
        let cuts = try BeatMontage.program(in: song, range: start...stop, pace: .halfBar, rotation: .min)
        let times: [Tick] = [3_840, 5_760, 7_680, 9_600, 11_520, 12_960, 13_920, 15_360]
        XCTAssertEqual(cuts.count, times.count)
        for (cut, tick) in zip(cuts, times) {
            XCTAssertEqual(cut.songSeconds, at(tick, from: start))
        }
        assertCoverage(cuts, seconds: at(stop, from: start))
        let pairs = try BeatMontage.program(in: song, range: 2 * bar ... stop, pace: .twoBars, rotation: .max)
        XCTAssertEqual(pairs.count, 2)
        XCTAssertEqual(pairs.last?.songSeconds, at(13_920, from: 2 * bar))
    }

    func testOffOriginCutsCoverTheExactMixEvenWhenRoundingDurationWouldLoseASample() throws {
        var song = Project(tempo: 151)
        try camera(20, in: &song)
        let cuts = try BeatMontage.program(in: song, range: bar...9 * bar, pace: .beat, rotation: 0)
        let span = VideoExportPlan.seconds(of: bar...9 * bar, in: song)
        let length = (span.to * rate).rounded() - (span.from * rate).rounded()
        XCTAssertEqual(length, ((span.to - span.from) * rate).rounded() + 1)
        assertCoverage(cuts, seconds: length / rate)
    }

    func testFastBeatsSkipShortShotsAndKeepTheEnd() throws {
        var song = Project(tempo: 240)
        song.timeSignatureChanges = [.init(tick: bar, signature: TimeSignature(3, 4))]
        try camera(4, in: &song)
        let cuts = try BeatMontage.program(in: song, range: 0...bar + 2_880, pace: .beat, rotation: 0)
        XCTAssertEqual(cuts.map(\.songSeconds), [0, 0.5, 1])
        assertCoverage(cuts, seconds: 1.75)
    }

    func testInvalidRangesAndMissingPicturesFailWithoutReturningAPartialEdit() throws {
        var song = Project(tempo: 120)
        for range: ClosedRange<Tick> in [-bar...0, 0...0, 0...1, 0...61 * bar, 0...Tick.max] {
            XCTAssertThrowsError(try BeatMontage.program(in: song, range: range, pace: .beat, rotation: 0)) {
                XCTAssertEqual($0 as? BeatMontage.Failure, .range)
            }
        }
        XCTAssertThrowsError(try BeatMontage.program(in: song, range: 0...bar, pace: .beat, rotation: 0)) {
            XCTAssertEqual($0 as? BeatMontage.Failure, .picture)
        }
        try camera(1, in: &song)
        XCTAssertThrowsError(try BeatMontage.program(in: song, range: 0...bar, pace: .bar, rotation: 0)) {
            XCTAssertEqual($0 as? BeatMontage.Failure, .shortTake)
        }
    }

    func testCancelledPlanningCannotProduceAClip() async throws {
        var song = Project(tempo: 120)
        try camera(20, in: &song)
        let task = Task { [song] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try BeatMontage.program(in: song, range: 0...3_840, pace: .bar, rotation: 0)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled planning returned an edit.")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}
