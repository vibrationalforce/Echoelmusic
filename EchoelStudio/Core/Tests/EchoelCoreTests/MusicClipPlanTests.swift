import Foundation
import XCTest
@testable import EchoelCore

final class MusicClipPlanTests: XCTestCase {
    private typealias Plan = MusicClipPlan
    private let bar: Tick = 3_840 // At 120 BPM in 4/4 a bar lasts two seconds.
    private let request = #"{"kind":"echoel.reel.v1","seconds":15,"frame":"9:16","variants":2}"#

    private func brief(_ count: Int = 1) -> Plan.Brief {
        var value = Plan.Brief()
        value.seconds = 15
        value.variants = count
        return value
    }

    @discardableResult
    private func take(_ seconds: Int, in project: inout Project, start: Tick = 0, skip: Int = 0) throws -> MediaID {
        let track = TrackID(), region = RegionID()
        let name = "Camera \(project.tracks.count + 1)"
        let file = MediaFile(name: name, path: "Media/\(name).mov", frameCount: (seconds + skip) * 48_000,
                             sampleRate: 48_000, kind: .video)
        try Command.addTrack(id: track, name: name, kind: .video, index: nil).apply(to: &project)
        try Command.addMedia(file).apply(to: &project)
        try Command.placeVideo(track: track, id: region, media: file.id, start: start).apply(to: &project)
        if skip > 0 {
            try Command.trimRegion(track: track, region, offset: skip * 48_000, length: seconds * 48_000).apply(to: &project)
        }
        return file.id
    }

    func testAssistantBriefAcceptsOnlyTheSupportedFramesAndDurations() throws {
        for (frame, length) in zip(Plan.Brief.shapes, [15, 30, 60, 90]) {
            let text = request.replacingOccurrences(of: "9:16", with: frame.title)
                .replacingOccurrences(of: "15", with: String(length))
            let value = try Plan.Brief.read(Data(text.utf8))
            XCTAssertEqual(value.frame, frame)
            XCTAssertEqual(value.seconds, length)
            XCTAssertEqual(value.variants, 2)
        }
        var invalid = brief()
        invalid.frame = .spherical
        XCTAssertThrowsError(try Plan.propose(in: Project(), brief: invalid, playhead: 0))
    }

    func testInvalidExtraAndDuplicateFieldsCannotChangeABrief() {
        let stem = String(request.dropLast())
        let bad = [
            stem + #","publish":true}"#, stem + #","variants":1}"#, stem + #","seconds":15}"#,
            request.replacingOccurrences(of: "9:16", with: "360°"),
            request.replacingOccurrences(of: "v1", with: "v2"),
            request.replacingOccurrences(of: "15", with: "42"),
            request.replacingOccurrences(of: ":2}", with: ":4}"),
            request.replacingOccurrences(of: ":2}", with: ":0}"),
            request.replacingOccurrences(of: ":2}", with: ":true}"),
            request + String(repeating: " ", count: Plan.Brief.byteLimit), "{}", ""
        ]
        for text in bad { XCTAssertThrowsError(try Plan.Brief.read(Data(text.utf8)), text) }
    }

    func testDropKeepsOneBarOfBuildUpAheadOfPlayheadAndOtherMarkers() throws {
        var song = Project(tempo: 120)
        try take(70, in: &song)
        song.markers = [.init(tick: bar, name: "Verse"), .init(tick: 12 * bar + 960, name: "Main DROP #2")]
        let clip = try XCTUnwrap(Plan.propose(in: song, brief: brief(), playhead: 0).first)
        XCTAssertEqual(clip.anchor, .marker("Main DROP #2"))
        XCTAssertEqual(clip.firstBar, 12)
        XCTAssertEqual(clip.lastBar, 19)
        XCTAssertEqual(clip.range, 11 * bar ... 19 * bar)
        XCTAssertEqual(clip.seconds, 16)
    }

    func testPreviousBreakDoesNotConsumeADropOnItsExclusiveEnd() throws {
        var song = Project(tempo: 120)
        try take(32, in: &song)
        song.markers = [.init(tick: 0, name: "Break"), .init(tick: 8 * bar, name: "Drop")]
        let clips = try Plan.propose(in: song, brief: brief(2), playhead: 0)
        XCTAssertEqual(clips.map(\.anchor), [.marker("Break"), .marker("Drop")])
        XCTAssertEqual(clips.map(\.range), [0 ... 8 * bar, 8 * bar ... 16 * bar])
    }

    func testVariantsAreDisjointRepeatableAndLeaveTheProjectUnchanged() throws {
        var song = Project(tempo: 120)
        try take(90, in: &song)
        let before = try ProjectCodec.encode(song)
        for count in 1...3 {
            let clips = try Plan.propose(in: song, brief: brief(count), playhead: 8 * bar + 1)
            XCTAssertEqual(clips.count, count)
            XCTAssertEqual(clips.first?.anchor, .playhead)
            XCTAssertEqual(clips, try Plan.propose(in: song, brief: brief(count), playhead: 8 * bar + 1))
            let ordered = clips.sorted { $0.firstBar < $1.firstBar }
            for (a, b) in zip(ordered, ordered.dropFirst()) {
                XCTAssertLessThanOrEqual(a.range.upperBound, b.range.lowerBound)
            }
        }
        XCTAssertEqual(try ProjectCodec.encode(song), before)
    }

    func testSpokenPhraseAtEndChoosesTheOtherBarLineAndNeverCutsACue() throws {
        var song = Project(tempo: 120)
        try take(48, in: &song)
        song.subtitles = [.init(start: 0, end: 7 * bar, text: "whole"),
                          .init(start: 8 * bar - 300, end: 8 * bar + 400, text: "across the cut")]
        let clips = try Plan.propose(in: song, brief: brief(3), playhead: 0)
        XCTAssertEqual(clips.first?.seconds, 14)
        XCTAssertEqual(clips.first?.cues, 1)
        for clip in clips {
            for cue in song.subtitles {
                for edge in [clip.range.lowerBound, clip.range.upperBound] {
                    XCTAssertFalse(cue.start < edge && edge < cue.end)
                }
            }
        }
    }

    func testTempoRampAndMeterChangeUseRealElapsedTime() throws {
        var song = Project(tempo: 120)
        song.tempoChanges = [.init(tick: 2 * bar, bpm: 60, curve: .linear)]
        song.timeSignatureChanges = [.init(tick: 2 * bar, signature: TimeSignature(3, 4))]
        try take(30, in: &song)
        let clip = try XCTUnwrap(Plan.propose(in: song, brief: brief(), playhead: 0).first)
        XCTAssertEqual(clip.lastBar, 5)
        XCTAssertEqual(clip.range.upperBound, 2 * bar + 3 * 2_880)
        XCTAssertEqual(clip.seconds, 8 * log(2.0) + 9, accuracy: 1e-8)
    }

    func testEmptyMutedAndShortMaterialCannotCreatePhantomShots() throws {
        var song = Project(tempo: 120)
        XCTAssertTrue(try Plan.propose(in: song, brief: brief(), playhead: 0).isEmpty)
        let muted = try take(80, in: &song)
        let track = try XCTUnwrap(song.tracks.first)
        try Command.setMute(track.id, true).apply(to: &song)
        try take(12, in: &song)
        let hits = [muted: Hits.FileHits(sounds: [2], cuts: [4])]
        XCTAssertTrue(try Plan.propose(in: song, brief: brief(), playhead: 0, hits: hits).isEmpty)
    }

    func testPictureGapsAreNeverSplicedOutOrFilled() throws {
        var song = Project(tempo: 120)
        try take(8, in: &song)
        try take(8, in: &song, start: 5 * bar)
        XCTAssertTrue(try Plan.propose(in: song, brief: brief(), playhead: 0).isEmpty)
        try take(14, in: &song, start: 12 * bar)
        let clips = try Plan.propose(in: song, brief: brief(3), playhead: 0)
        XCTAssertEqual(clips.map(\.range), [12 * bar ... 19 * bar])
        XCTAssertEqual(clips.first?.anchor, .footage)
    }

    func testOnlyVisibleEventsInsideASlippedTakeCanAnchorAClip() throws {
        var song = Project(tempo: 120)
        let camera = try take(40, in: &song, start: 3 * bar, skip: 8)
        let hits = [camera: Hits.FileHits(sounds: [1, 16.3], cuts: [5, 48])]
        let clips = try Plan.propose(in: song, brief: brief(), playhead: 0, hits: hits)
        XCTAssertEqual(clips.first?.anchor, .onset)
        XCTAssertEqual(clips.first?.range.lowerBound, 7 * bar)
    }

    func testCoveredTakeDoesNotContributeHitsOrExtraShots() throws {
        var song = Project(tempo: 120)
        let top = try take(20, in: &song)
        let below = try take(44, in: &song)
        let hits = [top: Hits.FileHits(sounds: [1], cuts: []), below: Hits.FileHits(sounds: [2], cuts: [4])]
        let clips = try Plan.propose(in: song, brief: brief(2), playhead: .max, hits: hits)
        XCTAssertEqual(clips.map(\.anchor), [.pictureCut, .onset])
        XCTAssertEqual(clips.map(\.firstBar), [11, 1])
        XCTAssertEqual(clips.map(\.shots), [1, 1])
    }

    func testCancelledTaskNeverReturnsAProposal() async throws {
        var song = Project(tempo: 120)
        try take(70, in: &song)
        let task = Task { [song] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try Plan.propose(in: song, brief: Plan.Brief(), playhead: 0)
        }
        do {
            _ = try await task.value
            XCTFail("Cancelled clip planning returned a result")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
    }
}
